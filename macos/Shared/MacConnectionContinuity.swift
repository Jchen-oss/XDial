import Foundation
#if XDIAL_STORE
import Security
#endif

/// Guards macOS `NETransparentProxyManager` against On-Demand deadlocks.
///
/// On macOS, enabling VPN On-Demand with a connect-on-any-interface rule on
/// `NETransparentProxyManager` registers an inactive, compulsory kernel
/// NECP network agent before `startProxy` succeeds. That causes outbound BSD
/// sockets (including the extension's own upstream dial) to fail immediately
/// with `EHOSTUNREACH` and drives `NWPathMonitor` to `.requiresConnection`,
/// deadlocking Underlay capture and blocking host networking until On-Demand
/// is disabled. macOS must therefore never enable On-Demand on Transparent
/// Proxy and must actively disarm any stale On-Demand rules left by earlier
/// builds.
enum TransparentProxyOnDemandPolicy {
    static func needsDisarm(
        isOnDemandEnabled: Bool,
        onDemandRuleCount: Int
    ) -> Bool {
        isOnDemandEnabled || onDemandRuleCount > 0
    }

    static func shouldStopOrphanedSessionAfterDisarm(
        disarmedStaleOnDemand: Bool,
        hasActiveHostStartAttempt: Bool,
        sessionState: TransparentProxyManagerCandidateState
    ) -> Bool {
        guard disarmedStaleOnDemand, !hasActiveHostStartAttempt else {
            return false
        }
        return sessionState == .connecting || sessionState == .reasserting
    }

    static func shouldProbePreferencesToDisarmOnUnderlayFailure(
        pathStatus: String?
    ) -> Bool {
        pathStatus == "requires-connection"
    }
}

#if XDIAL_STORE
/// Best-effort scrubber for legacy Keychain items written by the retired macOS
/// Store On-Demand start envelope so upgraded hosts leave no unused profile
/// secrets in the shared Data Protection Keychain.
enum MacLegacyOnDemandKeychainCleaner {
    static let infoKey = "XDialSharedKeychainAccessGroup"
    static let service = "com.xd.xdial.macos.on-demand"
    static let legacyAccounts = [
        "start-envelope-v1",
        "start-envelope-revocation-v1",
    ]

    static func accessGroup(bundle: Bundle = .main) -> String? {
        guard let raw = bundle.object(forInfoDictionaryKey: infoKey) as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else {
            return nil
        }
        return trimmed
    }

    static func clear(bundle: Bundle = .main) {
        guard let accessGroup = accessGroup(bundle: bundle) else { return }
        for account in legacyAccounts {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrAccessGroup as String: accessGroup,
                kSecUseDataProtectionKeychain as String: true,
            ]
            SecItemDelete(query as CFDictionary)
        }
    }
}
#endif

/// Persists the user's active connection intent across non-user process
/// terminations (TestFlight / App Store updates, crashes, OS restarts) so the
/// next launch restores the VPN automatically unless the user explicitly
/// disconnected or quit.
struct MacConnectionContinuityIntent: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let scenarioID: String
    let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case scenarioID = "scenario_id"
        case updatedAt = "updated_at"
    }
}

enum MacConnectionContinuityDecision: Equatable, Sendable {
    case reconnect(scenarioID: String)
    case reconnectActiveScenario

    var expectedScenarioID: String? {
        switch self {
        case let .reconnect(scenarioID): scenarioID
        case .reconnectActiveScenario: nil
        }
    }
}

enum MacConnectionContinuityStore {
    static let storageKey = "xdial.connection.continuity-intent"

    static func recordConnected(
        scenarioID: String,
        now: Date = Date(),
        defaults: UserDefaults
    ) {
        let trimmed = scenarioID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let intent = MacConnectionContinuityIntent(
            schemaVersion: MacConnectionContinuityIntent.currentSchemaVersion,
            scenarioID: trimmed,
            updatedAt: now
        )
        if let data = try? JSONEncoder().encode(intent) {
            defaults.set(data, forKey: storageKey)
        }
    }

    static func loadDecision(
        activeScenarioID: String,
        defaults: UserDefaults
    ) -> MacConnectionContinuityDecision? {
        guard let data = defaults.data(forKey: storageKey),
              let intent = try? JSONDecoder().decode(
                  MacConnectionContinuityIntent.self,
                  from: data
              ),
              intent.schemaVersion == MacConnectionContinuityIntent.currentSchemaVersion
        else {
            defaults.removeObject(forKey: storageKey)
            return nil
        }
        let savedID = intent.scenarioID.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let activeID = activeScenarioID.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !savedID.isEmpty, !activeID.isEmpty else {
            return nil
        }
        if savedID == activeID {
            return .reconnect(scenarioID: savedID)
        }
        return .reconnectActiveScenario
    }

    static func clear(defaults: UserDefaults) {
        defaults.removeObject(forKey: storageKey)
    }
}
