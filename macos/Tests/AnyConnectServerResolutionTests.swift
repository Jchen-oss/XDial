import XCTest

final class AnyConnectServerResolutionTests: XCTestCase {
    private let schedule: [TimeInterval] = [2, 5, 10, 20, 30]

    func testValidIPv4ResolutionReturnsTrimmedAddress() throws {
        let address = try AnyConnectServerResolution.resolve(
            value: " 198.51.100.7 \n",
            message: "",
            retryable: false,
            taskID: "line:vpn-1"
        )
        XCTAssertEqual(address, "198.51.100.7")
    }

    func testTransientLookupFailureProducesRetryableLineReadinessFailure() {
        XCTAssertThrowsError(
            try AnyConnectServerResolution.resolve(
                value: "",
                message: "server IPv4 lookup failed",
                retryable: true,
                taskID: "line:vpn-1"
            )
        ) { error in
            guard let failure = error as? ConnectionRuntimeFailure else {
                return XCTFail("expected ConnectionRuntimeFailure, got \(error)")
            }
            XCTAssertEqual(failure.code, AnyConnectServerResolution.transientCode)
            XCTAssertEqual(failure.message, "server IPv4 lookup failed")
            XCTAssertEqual(failure.attributedTaskID, "line:vpn-1")

            let report = failedReport(from: failure)
            XCTAssertTrue(AutomaticReconnectFailurePolicy.isTransient(report.error))
            let policy = AutomaticReconnectRetryPolicy(delays: schedule)
            XCTAssertEqual(
                policy.delay(
                    after: report,
                    attemptsUsed: 0,
                    trigger: .unexpectedDisconnect
                ),
                2
            )
        }
    }

    func testTerminalLookupFailureStopsAutomaticReconnect() {
        for message in [
            "server IPv4 lookup failed",
            "server endpoint is invalid",
            "server endpoint is not IPv4",
        ] {
            XCTAssertThrowsError(
                try AnyConnectServerResolution.resolve(
                    value: "",
                    message: message,
                    retryable: false,
                    taskID: "line:vpn-1"
                )
            ) { error in
                guard let failure = error as? ConnectionRuntimeFailure else {
                    return XCTFail("expected ConnectionRuntimeFailure, got \(error)")
                }
                XCTAssertEqual(failure.code, AnyConnectServerResolution.terminalCode)
                XCTAssertEqual(failure.message, message)
                let report = failedReport(from: failure)
                XCTAssertFalse(
                    AutomaticReconnectFailurePolicy.isTransient(report.error)
                )
                let policy = AutomaticReconnectRetryPolicy(delays: schedule)
                XCTAssertNil(
                    policy.delay(
                        after: report,
                        attemptsUsed: 0,
                        trigger: .unexpectedDisconnect
                    )
                )
            }
        }
    }

    func testEmptyOrNonIPv4ResultFailsClosedAsTerminal() {
        for (value, retryable) in [("", true), ("2001:db8::1", true), ("not-an-ip", false)] {
            XCTAssertThrowsError(
                try AnyConnectServerResolution.resolve(
                    value: value,
                    message: "",
                    retryable: retryable,
                    taskID: "line:vpn-1"
                )
            ) { error in
                guard let failure = error as? ConnectionRuntimeFailure else {
                    return XCTFail("expected ConnectionRuntimeFailure, got \(error)")
                }
                XCTAssertEqual(failure.code, AnyConnectServerResolution.terminalCode)
                XCTAssertEqual(
                    failure.message,
                    AnyConnectServerResolution.fallbackErrorMessage
                )
            }
        }
    }

    private func failedReport(
        from failure: ConnectionRuntimeFailure
    ) -> ConnectionReport {
        let plan = ConnectionPlan(
            schemaVersion: 3,
            scenario: ConnectionPlanScenario(id: "s1", name: "Office"),
            tasks: [
                ConnectionPlanTask(
                    id: "underlay:system",
                    kind: "underlay",
                    name: "Underlay",
                    preparation: "capture"
                ),
                ConnectionPlanTask(
                    id: "line:vpn-1",
                    kind: "line",
                    name: "Corp VPN",
                    preparation: "connect",
                    resourceID: "vpn-1",
                    resourceType: "vpn"
                ),
            ]
        )
        var report = ConnectionReport(transactionID: "tx-1", plan: plan)
        report.updateTask(id: "line:vpn-1", state: .running)
        report.fail(
            code: failure.code,
            message: failure.message,
            taskID: failure.attributedTaskID,
            evidence: failure.evidence
        )
        report.rollbackSessionTasks(
            systemTakeoverRemoved: true,
            cleanupComplete: true,
            finalState: .failed
        )
        return report
    }
}
