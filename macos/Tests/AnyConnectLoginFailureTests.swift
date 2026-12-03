import XCTest

final class AnyConnectLoginFailureTests: XCTestCase {
    func testClassifiesOnlyTheTwoLoginFailures() {
        let prefix = "anyconnect dial: AnyConnect connect: "
        XCTAssertEqual(AnyConnectLoginFailure(message: prefix + "authentication completed without a session token"), .missingToken)
        XCTAssertEqual(AnyConnectLoginFailure(message: prefix + "tunnel negotiation failed 401 Cookie is not acceptable"), .rejectedSession)
        XCTAssertEqual(AnyConnectLoginFailure(message: prefix + "tunnel negotiation failed 401"), .rejectedSession)
        XCTAssertEqual(
            AnyConnectLoginFailure(message: "连接启动失败\n诊断：stage=engine_failed, code=2, error=\(prefix)tunnel negotiation failed 401, retry=false"),
            .rejectedSession
        )
        XCTAssertNil(AnyConnectLoginFailure(message: prefix + "tunnel negotiation failed 4010"))
        XCTAssertNil(AnyConnectLoginFailure(message: prefix + "auth error 401 Unauthorized"))
        XCTAssertNil(AnyConnectLoginFailure(message: prefix + "tunnel negotiation failed 403 Forbidden"))
        XCTAssertNil(AnyConnectLoginFailure(message: "subscription returned 401 Unauthorized"))
    }

    func testRejectedSessionGuidanceLeadsWithConcurrentDeviceLimit() {
        let zh: (String, String) -> String = { zh, _ in zh }
        let en: (String, String) -> String = { _, en in en }

        let rejected = AnyConnectLoginFailure.rejectedSession
        XCTAssertEqual(rejected.reason(tr: zh), "VPN 网关拒绝了本次连接")
        XCTAssertEqual(rejected.reason(tr: en), "VPN gateway rejected this connection")

        let zhAdvice = rejected.advice(tr: zh)
        XCTAssertTrue(zhAdvice.hasPrefix("同一账号同时连接的设备数可能已达上限"))
        XCTAssertTrue(zhAdvice.contains("先断开其他设备"))
        XCTAssertTrue(zhAdvice.contains("网关会话策略限制"))
        XCTAssertFalse(zhAdvice.contains("密码"))

        let enAdvice = rejected.advice(tr: en)
        XCTAssertTrue(enAdvice.hasPrefix("Your account may have reached its concurrent device limit."))
        XCTAssertTrue(enAdvice.contains("Disconnect the VPN on another device"))
        XCTAssertTrue(enAdvice.contains("session policy"))
        XCTAssertFalse(enAdvice.lowercased().contains("password"))

        XCTAssertTrue(rejected.dialHint(tr: zh).contains("断开其他设备"))
        XCTAssertTrue(rejected.dialHint(tr: en).contains("Disconnect another device"))
    }

    func testMissingTokenGuidanceExplainsMissingCredential() {
        let zh: (String, String) -> String = { zh, _ in zh }
        let en: (String, String) -> String = { _, en in en }

        let missing = AnyConnectLoginFailure.missingToken
        XCTAssertEqual(missing.reason(tr: zh), "VPN 登录后未取得会话凭据")
        XCTAssertEqual(missing.reason(tr: en), "VPN sign-in returned no session token")
        XCTAssertTrue(missing.advice(tr: zh).contains("未下发会话凭据"))
        XCTAssertTrue(missing.advice(tr: en).contains("without issuing a session token"))
    }
}
