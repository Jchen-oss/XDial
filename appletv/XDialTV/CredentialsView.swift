import SwiftUI

/// AnyConnect 凭据输入。host/username 用 TextField，password 用 SecureField，
/// tvOS 上聚焦文本框并按中键会自动弹出屏幕键盘。
///
/// 遥控器输入保存在当前配置。绑定到 profile 里
/// VPN 类型的 Line（`vpnServer/vpnUsername/vpnPassword`），通过 index binding
/// 直接写回 @Published profile，避免操作 Line 值拷贝导致丢改动。
struct CredentialsView: View {
    @EnvironmentObject private var app: AppState

    private enum Field: Hashable {
        case host, username, password
    }
    @FocusState private var focus: Field?

    var body: some View {
        Group {
            if let idx = vpnLineIndex {
                form(lineIndex: idx)
            } else {
                noVPNLine
            }
        }
        .navigationTitle(app.tr("AnyConnect 凭据", "AnyConnect Credentials"))
    }

    // MARK: - 表单

    private func form(lineIndex idx: Int) -> some View {
        Form {
            Section {
                TextField(
                    app.tr("服务器地址", "Server host"),
                    text: fieldBinding(idx, \.vpnServer)
                )
                .focused($focus, equals: .host)
                #if os(tvOS)
                .textContentType(.URL)
                #endif

                TextField(
                    app.tr("用户名", "Username"),
                    text: fieldBinding(idx, \.vpnUsername)
                )
                .focused($focus, equals: .username)
                #if os(tvOS)
                .textContentType(.username)
                #endif

                SecureField(
                    app.tr("密码", "Password"),
                    text: fieldBinding(idx, \.vpnPassword)
                )
                .focused($focus, equals: .password)
                #if os(tvOS)
                .textContentType(.password)
                #endif
            } header: {
                Text(app.tr("凭据（\(app.profile.lines[idx].name)）",
                            "Credentials (\(app.profile.lines[idx].name))"))
            } footer: {
                Text(app.tr("填写你自己的 AnyConnect 服务器和账号。",
                            "Enter the server and account for your AnyConnect service."))
            }

            Section {
                NavigationLink(app.tr("从 Mac 或 iPhone 同步", "Sync from Mac or iPhone")) { SettingsView() }
            } footer: {
                Text(app.tr("在已填好账号的 Mac 或 iPhone 上打开 XDial，等到显示「已同步」。这台 Apple TV 使用同一 Apple 账号后会自动同步配置。", "Open XDial on the Mac or iPhone with your account details and wait for “Up to date”. Signed in to the same Apple Account, this Apple TV syncs automatically."))
            }

            Section {
                Button(app.tr("保存", "Save")) {
                    app.save()
                }
            }
        }
        .onAppear { focus = .host }
    }

    private var noVPNLine: some View {
        VStack(spacing: 24) {
            Image(systemName: "key.slash")
                .font(.system(size: 80))
                .foregroundStyle(.secondary)
            Text(app.tr("没有可编辑的 AnyConnect 线路", "No AnyConnect line to edit"))
                .font(.title2)
            Text(app.tr("当前配置还没有 AnyConnect 线路",
                        "The current configuration has no AnyConnect line"))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(80)
    }

    // MARK: - 选择要编辑的 VPN 线路

    /// 选中当前 active 场景实际用到的 VPN 线路；找不到则退回第一个 VPN 类型线路。
    private var vpnLineIndex: Int? {
        if let scenario = app.activeScenario {
            var usedIDs = Set(scenario.bindings.map { $0.lineID })
            if !scenario.defaultLineID.isEmpty { usedIDs.insert(scenario.defaultLineID) }
            if let idx = app.profile.lines.firstIndex(where: {
                $0.type == "vpn" && usedIDs.contains($0.id)
            }) {
                return idx
            }
        }
        return app.profile.lines.firstIndex { $0.type == "vpn" }
    }

    /// 对 profile.lines[idx] 的某个 String 字段做双向绑定，写回 @Published profile。
    private func fieldBinding(_ idx: Int, _ key: WritableKeyPath<Line, String>) -> Binding<String> {
        Binding(
            get: {
                guard app.profile.lines.indices.contains(idx) else { return "" }
                return app.profile.lines[idx][keyPath: key]
            },
            set: { newValue in
                guard app.profile.lines.indices.contains(idx) else { return }
                app.profile.lines[idx][keyPath: key] = newValue
            }
        )
    }
}
