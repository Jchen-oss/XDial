import Foundation
import UserNotifications

#if os(iOS)
import NetworkExtension
#endif

enum ConnectionNotice: Equatable {
    case disconnect(reconnecting: Bool)
    case reconnected
    case configurationDisabled
    case scenario

    #if os(macOS)
    case network(available: Bool)
    static let networkPreferenceKey = "xdial.notify.network"
    #endif

    static let disconnectPreferenceKey = "xdial.notify.disconnect"
    static let scenarioPreferenceKey = "xdial.notify.scenario"
    static let pendingReconnectKey = "xdial.notify.pendingReconnect"

    var preferenceKey: String {
        switch self {
        case .disconnect, .reconnected, .configurationDisabled: Self.disconnectPreferenceKey
        case .scenario: Self.scenarioPreferenceKey
        #if os(macOS)
        case .network: Self.networkPreferenceKey
        #endif
        }
    }

    struct Payload: Equatable {
        let title: String
        let body: String
    }

    #if os(iOS)
    static func forTunnelStop(
        _ reason: NEProviderStopReason,
        wasRunning: Bool,
        appRequestedStop: @autoclosure () -> Bool,
        reconnecting: @autoclosure () -> Bool = false
    ) -> Self? {
        guard wasRunning else { return nil }
        switch reason {
        case .configurationDisabled: return appRequestedStop() ? nil : .configurationDisabled
        case .providerFailed, .noNetworkAvailable, .unrecoverableNetworkChange,
             .connectionFailed, .internalError, .idleTimeout:
            return .disconnect(reconnecting: reconnecting())
        default: return nil
        }
    }
    #endif

    enum Submission: String { case submitted, disabled, failed }

    static var preferences: UserDefaults {
        #if os(iOS)
        UserDefaults(suiteName: XDialIdentity.appGroup)!
        #else
        xdialDefaults
        #endif
    }

    static func isDisconnectEnabled(defaults: UserDefaults = Self.preferences) -> Bool {
        defaults.bool(forKey: disconnectPreferenceKey)
    }

    static func markPendingReconnect(defaults: UserDefaults = Self.preferences) {
        guard isDisconnectEnabled(defaults: defaults) else {
            defaults.removeObject(forKey: pendingReconnectKey)
            return
        }
        defaults.set(true, forKey: pendingReconnectKey)
    }

    static func clearPendingReconnect(defaults: UserDefaults = Self.preferences) {
        defaults.removeObject(forKey: pendingReconnectKey)
    }

    static func consumePendingReconnect(defaults: UserDefaults = Self.preferences) -> Bool {
        guard defaults.bool(forKey: pendingReconnectKey) else { return false }
        defaults.removeObject(forKey: pendingReconnectKey)
        return true
    }

    func payload(chinese: Bool, scenarioName: String = "") -> Payload {
        switch self {
        #if os(macOS)
        case let .network(available):
            return Payload(
                title: chinese ? "系统网络已变化" : "Network changed",
                body: available
                    ? (chinese ? "网络可用" : "Network available")
                    : (chinese ? "网络不可用" : "Network unavailable")
            )
        #endif
        case let .disconnect(reconnecting):
            return Payload(
                title: chinese ? "XDial 意外断线" : "XDial disconnected unexpectedly",
                body: reconnecting
                    ? (chinese ? "正在重连…" : "Reconnecting…")
                    : ""
            )
        case .reconnected:
            return Payload(
                title: chinese ? "XDial 已重连" : "XDial reconnected",
                body: scenarioName
            )
        case .configurationDisabled:
            return Payload(
                title: chinese ? "XDial 已断开" : "XDial disconnected",
                body: chinese
                    ? "系统已停用 XDial 的 VPN 配置，流量已停止通过 XDial。"
                    : "The system disabled XDial’s VPN configuration. Traffic is no longer going through XDial."
            )
        case .scenario:
            return Payload(
                title: chinese ? "XDial 场景已切换" : "XDial switched scenarios",
                body: scenarioName
            )
        }
    }

    func post(scenarioName: String = "", completion: @escaping @Sendable (Submission) -> Void = { _ in }) {
        let defaults = Self.preferences
        guard defaults.bool(forKey: preferenceKey) else { completion(.disabled); return }
        let language = defaults.string(forKey: "xdial.language") ?? Locale.preferredLanguages.first
        let chinese = language?.hasPrefix("zh") == true
        let payload = payload(chinese: chinese, scenarioName: scenarioName)
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("XDial notification failed: %@", error.localizedDescription)
                completion(.failed)
            } else {
                completion(.submitted)
            }
        }
    }
}

struct ConnectionReconnectNoticeState: Equatable {
    private(set) var awaitingReconnect = false

    mutating func unexpectedDisconnect(
        willRetryNow: Bool,
        mayRecoverAutomatically: Bool,
        enabled: Bool
    ) -> ConnectionNotice {
        awaitingReconnect = enabled && (willRetryNow || mayRecoverAutomatically)
        return .disconnect(reconnecting: willRetryNow)
    }

    mutating func automaticReconnectCommitted() -> ConnectionNotice? {
        guard awaitingReconnect else { return nil }
        awaitingReconnect = false
        return .reconnected
    }

    mutating func clear() {
        awaitingReconnect = false
    }
}
