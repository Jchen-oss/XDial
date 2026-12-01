import Foundation
import Security

/// Secure start envelope written by the Store host app into the shared macOS
/// Data Protection Keychain so `XDialStoreProxy.appex` can reconnect on demand
/// after a TestFlight / App Store update or OS termination without requiring
/// the host app to be running.
struct MacOnDemandStartEnvelope: Codable, Equatable, Sendable {
    static let currentFormat = "xdial-macos-on-demand-start"
    static let currentSchemaVersion = 1
    static let maxProfileBytes = 2 * 1024 * 1024

    let format: String
    let schemaVersion: Int
    let scenarioID: String
    let profileJSON: String
    let ingress: ConnectionIngress
    let recordedAt: Date

    init(
        scenarioID: String,
        profileJSON: String,
        ingress: ConnectionIngress = .system,
        recordedAt: Date = Date()
    ) {
        self.format = Self.currentFormat
        self.schemaVersion = Self.currentSchemaVersion
        self.scenarioID = scenarioID
        self.profileJSON = profileJSON
        self.ingress = ingress
        self.recordedAt = recordedAt
    }

    enum CodingKeys: String, CodingKey {
        case format
        case schemaVersion = "schema_version"
        case scenarioID = "scenario_id"
        case profileJSON = "profile_json"
        case ingress
        case recordedAt = "recorded_at"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        format = try values.decode(String.self, forKey: .format)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        scenarioID = try values.decode(String.self, forKey: .scenarioID)
        profileJSON = try values.decode(String.self, forKey: .profileJSON)
        ingress = try values.decodeIfPresent(ConnectionIngress.self, forKey: .ingress) ?? .system
        recordedAt = try values.decode(Date.self, forKey: .recordedAt)
    }

    var isValid: Bool {
        format == Self.currentFormat
            && schemaVersion == Self.currentSchemaVersion
            && !scenarioID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !profileJSON.isEmpty
            && ingress.isValid
            && profileJSON.utf8.count <= Self.maxProfileBytes
    }
}

enum MacOnDemandStartEnvelopeStore {
    enum LoadResult: Equatable {
        case missing
        case available(MacOnDemandStartEnvelope)
        case unavailable(OSStatus)
        case corrupt
    }

    static let infoKey = "XDialSharedKeychainAccessGroup"
    static let service = "com.xd.xdial.macos.on-demand"
    static let account = "start-envelope-v1"
    static let revocationAccount = "start-envelope-revocation-v1"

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

    private static func baseQuery(
        accessGroup: String,
        account: String = account
    ) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    @discardableResult
    static func save(
        _ envelope: MacOnDemandStartEnvelope,
        bundle: Bundle = .main
    ) -> OSStatus {
        guard envelope.isValid else { return errSecParam }
        guard let accessGroup = accessGroup(bundle: bundle) else {
            return errSecMissingEntitlement
        }
        guard let data = try? JSONEncoder().encode(envelope) else {
            return errSecParam
        }
        var query = baseQuery(accessGroup: accessGroup)
        SecItemDelete(query as CFDictionary)
        SecItemDelete(
            baseQuery(
                accessGroup: accessGroup,
                account: revocationAccount
            ) as CFDictionary
        )
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil)
    }

    static func load(bundle: Bundle = .main) -> LoadResult {
        guard let accessGroup = accessGroup(bundle: bundle) else {
            return .unavailable(errSecMissingEntitlement)
        }
        var query = baseQuery(accessGroup: accessGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var output: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &output)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess else { return .unavailable(status) }
        guard let data = output as? Data,
              let envelope = try? JSONDecoder().decode(
                  MacOnDemandStartEnvelope.self,
                  from: data
              ),
              envelope.isValid else {
            return .corrupt
        }
        return .available(envelope)
    }

    @discardableResult
    static func clear(bundle: Bundle = .main) -> OSStatus {
        guard let accessGroup = accessGroup(bundle: bundle) else {
            return errSecMissingEntitlement
        }
        let status = SecItemDelete(baseQuery(accessGroup: accessGroup) as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }

    @discardableResult
    static func revoke(scenarioID: String, bundle: Bundle = .main) -> OSStatus {
        guard let accessGroup = accessGroup(bundle: bundle), !scenarioID.isEmpty else {
            return errSecParam
        }
        let query = baseQuery(
            accessGroup: accessGroup,
            account: revocationAccount
        )
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(scenarioID.utf8)
        item[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    static func consumeRevocation(bundle: Bundle = .main) -> String? {
        guard let accessGroup = accessGroup(bundle: bundle) else { return nil }
        var query = baseQuery(
            accessGroup: accessGroup,
            account: revocationAccount
        )
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var output: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &output) == errSecSuccess,
              let data = output as? Data,
              let scenarioID = String(data: data, encoding: .utf8),
              !scenarioID.isEmpty else { return nil }
        SecItemDelete(query as CFDictionary)
        return scenarioID
    }
}

/// Decides whether an On-Demand startup failure should revoke the saved
/// envelope. Transient network/readiness failures preserve the envelope so
/// macOS retries when connectivity returns; terminal auth/config errors clear
/// it so On-Demand never loops on invalid credentials or configuration.
enum MacOnDemandFailurePolicy {
    static func shouldClearEnvelope(
        startedFromOnDemand _: Bool,
        code: String?,
        evidence: ConnectionFailureEvidence? = nil
    ) -> Bool {
        guard let code, !code.isEmpty else { return false }
        let error = ConnectionReportError(
            code: code,
            message: "",
            taskID: "",
            evidence: evidence
        )
        return !AutomaticReconnectFailurePolicy.isTransient(error)
    }
}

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
