import Foundation

/// Classify only failures at the AnyConnect login/CONNECT boundary.
/// A 401 from a subscription or a different VPN request has a different remedy.
enum AnyConnectLoginFailure: Equatable, Sendable {
    case missingToken
    case rejectedSession

    init?(message: String) {
        let prefix = "AnyConnect connect: "
        if message.contains(prefix + "authentication completed without a session token") {
            self = .missingToken
        } else if let range = message.range(of: prefix + "tunnel negotiation failed 401"),
                  message[range.upperBound...].first.map({ !$0.isNumber && !$0.isLetter }) ?? true {
            self = .rejectedSession
        } else {
            return nil
        }
    }

    func reason(tr: (String, String) -> String) -> String {
        switch self {
        case .missingToken:
            tr("VPN 登录后未取得会话凭据", "VPN sign-in returned no session token")
        case .rejectedSession:
            tr("VPN 网关拒绝了本次连接", "VPN gateway rejected this connection")
        }
    }

    func advice(tr: (String, String) -> String) -> String {
        switch self {
        case .missingToken:
            tr(
                "网关完成了登录响应但未下发会话凭据。请检查当前网络是否需要网页认证或拦截了连接，再重新尝试；若仍失败，请联系管理员检查网关配置。",
                "The gateway finished sign-in without issuing a session token. Check whether the current network requires a captive portal sign-in or intercepted the connection, then try again. If it keeps failing, contact your admin."
            )
        case .rejectedSession:
            tr(
                "同一账号同时连接的设备数可能已达上限，请先断开其他设备（如电脑、路由器或其他手机）上的 VPN 后重试；若仍失败，可能是网关会话策略限制或临时会话失效，请联系管理员检查。",
                "Your account may have reached its concurrent device limit. Disconnect the VPN on another device (such as a computer, router, or another phone) and try again. If it still fails, the gateway's session policy or a temporary session rejection may be blocking it—contact your admin."
            )
        }
    }

    func dialHint(tr: (String, String) -> String) -> String {
        switch self {
        case .missingToken:
            tr("点按拨盘重新尝试", "Click the dial to try again")
        case .rejectedSession:
            tr("断开其他设备后点拨盘重试", "Disconnect another device, then retry")
        }
    }
}
