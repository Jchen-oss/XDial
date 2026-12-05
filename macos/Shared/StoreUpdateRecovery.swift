import Foundation

/// Cross-version state persisted in the macOS Store App Group container so a
/// bundled LaunchAgent can relaunch XDial and restore an active connection
/// after TestFlight / Mac App Store replaces the app bundle in the background.
///
/// Contains only non-sensitive lifecycle metadata (no credentials, server
/// addresses, or Profile contents).
struct StoreUpdateRecoveryState: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var wantsConnection: Bool
    var cleanQuit: Bool
    var activeScenarioID: String?
    var hostBundleFingerprint: String
    var hostPID: Int32
    var lastRecoveredFingerprint: String?
    var lastRecoveryAttemptAt: Date?
    var updatedAt: Date

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        wantsConnection: Bool,
        cleanQuit: Bool,
        activeScenarioID: String? = nil,
        hostBundleFingerprint: String,
        hostPID: Int32,
        lastRecoveredFingerprint: String? = nil,
        lastRecoveryAttemptAt: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.wantsConnection = wantsConnection
        self.cleanQuit = cleanQuit
        self.activeScenarioID = activeScenarioID
        self.hostBundleFingerprint = hostBundleFingerprint
        self.hostPID = hostPID
        self.lastRecoveredFingerprint = lastRecoveredFingerprint
        self.lastRecoveryAttemptAt = lastRecoveryAttemptAt
        self.updatedAt = updatedAt
    }

    var isSupportedSchema: Bool {
        schemaVersion == Self.currentSchemaVersion
    }
}

/// Computes an on-disk fingerprint of an app bundle without relying on
/// `Bundle.main.infoDictionary` caching, so a running helper detects an
/// in-place App Store / TestFlight replacement immediately.
enum StoreBundleFingerprint {
    static func compute(bundleURL: URL, fileManager: FileManager = .default) -> String? {
        let infoURL = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any]
        else {
            return nil
        }

        let shortVersion = (plist["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let buildVersion = (plist["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sourceRevision = (plist["XDialSourceRevision"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let executableName = (plist["CFBundleExecutable"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard !shortVersion.isEmpty || !buildVersion.isEmpty else {
            return nil
        }

        var modTimeMs: Int64 = 0
        var fileSize: Int64 = 0
        if !executableName.isEmpty {
            let executableURL = bundleURL
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("MacOS", isDirectory: true)
                .appendingPathComponent(executableName, isDirectory: false)
            if let attributes = try? fileManager.attributesOfItem(atPath: executableURL.path) {
                if let modified = attributes[.modificationDate] as? Date {
                    modTimeMs = Int64((modified.timeIntervalSince1970 * 1000).rounded())
                }
                if let size = attributes[.size] as? NSNumber {
                    fileSize = size.int64Value
                }
            }
        }

        return "v=\(shortVersion)|b=\(buildVersion)|r=\(sourceRevision)|m=\(modTimeMs)|s=\(fileSize)"
    }
}

/// Pure decision policy for the Store update-recovery LaunchAgent and the
/// relaunched host app.
enum StoreUpdateRecoveryPolicy {
    enum AgentAction: Equatable {
        case none
        /// Bundle on disk already differs from what the host ran; relaunch now.
        case relaunchNow(targetFingerprint: String)
        /// Host vanished unexpectedly while connected, likely because
        /// installcoordinationd terminated it before swapping the bundle on disk.
        /// Wait for the swap / RBSPreventLaunchLimitation to settle, then relaunch.
        case waitAndRetry(targetFingerprint: String)
        /// The bundle is temporarily unreadable during an in-place replacement.
        case waitForBundle
    }

    struct HostLaunchReconnect: Equatable {
        /// Preferred scenario ID if known; empty string means use active scenario.
        let scenarioID: String
        let bundleUpdated: Bool
    }

    /// Mirrors `SMAppService.Status` without linking `ServiceManagement` into
    /// shared/extension targets.
    enum LaunchAgentRegistrationStatus: Equatable {
        case notRegistered
        case enabled
        case requiresApproval
        case notFound
        case unknown
    }

    enum LaunchAgentRegistrationAction {
        case keep, register, replaceEnabled
    }

    static func launchAgentRegistrationAction(
        status: LaunchAgentRegistrationStatus,
        currentFingerprint: String,
        registeredFingerprint: String?
    ) -> LaunchAgentRegistrationAction {
        switch status {
        // A bundled agent that BTM has never registered may also report notFound.
        case .notRegistered, .notFound:
            return .register
        case .enabled:
            // A legacy agent can survive the bundle swap and miss the host exit.
            // Missing registration metadata is expected on its first upgrade.
            if !currentFingerprint.isEmpty && currentFingerprint != registeredFingerprint {
                return .replaceEnabled
            }
            return .keep
        case .requiresApproval, .unknown:
            return .keep
        }
    }

    static let sameFingerprintRetryCooldown: TimeInterval = 300
    static let retryIntervalsSeconds: [TimeInterval] = [1, 2, 3, 5, 5, 8, 8, 10, 12, 15, 20]
    static let sameFingerprintSettleDelay: TimeInterval = 6

    static func evaluateAgent(
        state: StoreUpdateRecoveryState?,
        onDiskFingerprint: String?,
        hostIsRunning: Bool,
        now: Date = Date()
    ) -> AgentAction {
        guard let state,
              state.isSupportedSchema,
              state.wantsConnection,
              !state.cleanQuit,
              !hostIsRunning
        else {
            return .none
        }

        guard let onDiskFingerprint, !onDiskFingerprint.isEmpty else {
            return .waitForBundle
        }

        let bundleChanged = !state.hostBundleFingerprint.isEmpty
            && onDiskFingerprint != state.hostBundleFingerprint

        if bundleChanged {
            // Only attempt once per updated bundle fingerprint so a broken new
            // build can never trigger a relaunch loop.
            if state.lastRecoveredFingerprint == onDiskFingerprint {
                return .none
            }
            return .relaunchNow(targetFingerprint: onDiskFingerprint)
        }

        // Same fingerprint on disk: either installcoordinationd killed the host
        // and appinstalld has not finished swapping the bundle yet, or the host
        // was killed unexpectedly while connected. Guard with a cooldown so a
        // crashing build cannot spin.
        if state.lastRecoveredFingerprint == onDiskFingerprint,
           let lastAttempt = state.lastRecoveryAttemptAt,
           now.timeIntervalSince(lastAttempt) < sameFingerprintRetryCooldown {
            return .none
        }
        return .waitAndRetry(targetFingerprint: onDiskFingerprint)
    }

    static func evaluateHostLaunch(
        state: StoreUpdateRecoveryState?,
        currentFingerprint: String?
    ) -> HostLaunchReconnect? {
        guard let state,
              state.isSupportedSchema,
              state.wantsConnection,
              !state.cleanQuit,
              let currentFingerprint,
              !currentFingerprint.isEmpty
        else {
            return nil
        }

        let bundleUpdated = !state.hostBundleFingerprint.isEmpty
            && state.hostBundleFingerprint != currentFingerprint
        let relaunchedByAgent = state.lastRecoveredFingerprint == currentFingerprint

        guard bundleUpdated || relaunchedByAgent else {
            return nil
        }
        return HostLaunchReconnect(
            scenarioID: state.activeScenarioID ?? "",
            bundleUpdated: bundleUpdated
        )
    }
}

enum StoreUpdateRecoveryStore {
    static let fileName = "store-update-recovery.json"

    static func defaultFileURL(
        appGroupIdentifier: String = XDialBuildIdentity.appGroupIdentifier,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let container = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            return nil
        }
        return container.appendingPathComponent(fileName, isDirectory: false)
    }

    static func load(from fileURL: URL? = defaultFileURL()) -> StoreUpdateRecoveryState? {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL)
        else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let state = try? decoder.decode(StoreUpdateRecoveryState.self, from: data),
              state.isSupportedSchema
        else {
            return nil
        }
        return state
    }

    @discardableResult
    static func save(
        _ state: StoreUpdateRecoveryState,
        to fileURL: URL? = defaultFileURL()
    ) -> Bool {
        guard let fileURL else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(state) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func clear(at fileURL: URL? = defaultFileURL()) {
        guard let fileURL else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}
