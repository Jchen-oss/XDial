import SwiftUI
import UserNotifications

final class ConnectionNoticePresenter: NSObject, UNUserNotificationCenterDelegate {
    @MainActor static let shared = ConnectionNoticePresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

struct ConnectionNoticeSettings: View {
    let chinese: Bool
    var onChange: (() -> Void)? = nil
    @AppStorage(ConnectionNotice.disconnectPreferenceKey, store: ConnectionNotice.preferences) private var disconnect = false
    @AppStorage(ConnectionNotice.scenarioPreferenceKey, store: ConnectionNotice.preferences) private var scenario = false
    #if os(macOS)
    @AppStorage(ConnectionNotice.networkPreferenceKey, store: ConnectionNotice.preferences) private var network = false
    #else
    private let network = false
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var denied = false
    @State private var requestFailed = false

    var body: some View {
        Toggle(
            chinese ? "意外断线与重连时通知" : "Notify on unexpected disconnect and reconnect",
            isOn: Binding(get: { disconnect }, set: {
                ConnectionNotice.setDisconnectEnabled($0)
                onChange?()
            })
        )
            .task(id: scenePhase) {
                denied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
            }
            .onChange(of: disconnect) { _, enabled in
                if enabled {
                    requestPermission()
                }
            }
        Toggle(
            chinese ? "场景切换时通知" : "Notify on scenario change",
            isOn: Binding(get: { scenario }, set: {
                scenario = $0
                onChange?()
            })
        )
            .onChange(of: scenario) { _, enabled in
                if enabled { requestPermission() }
            }
        #if os(macOS)
        Toggle(
            chinese ? "网络变化时通知" : "Notify on network change",
            isOn: Binding(get: { network }, set: {
                network = $0
                onChange?()
            })
        )
            .onChange(of: network) { _, enabled in
                if enabled { requestPermission() }
            }
        #endif
        if disconnect || scenario || network {
            if denied {
                Text(chinese ? "请在系统通知设置中允许 XDial 发送通知。" : "Allow XDial in system notification settings.")
                    .font(.footnote)
            } else if requestFailed {
                Text(chinese ? "请求通知权限失败，请在系统设置中检查通知权限。" : "Couldn't request permission. Check system notification settings.")
                    .font(.footnote)
            }
        }

    }

    private func requestPermission() {
        Task {
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                denied = !granted
                requestFailed = false
            } catch {
                requestFailed = true
            }
        }
    }
}
