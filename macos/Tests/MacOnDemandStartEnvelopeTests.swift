import XCTest

final class MacOnDemandStartEnvelopeTests: XCTestCase {
    func testEnvelopeRoundTripAndValidation() throws {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let envelope = MacOnDemandStartEnvelope(
            scenarioID: "scenario-1",
            profileJSON: #"{"active_scenario_id":"scenario-1"}"#,
            recordedAt: now
        )
        XCTAssertTrue(envelope.isValid)

        let data = try JSONEncoder().encode(envelope)
        let decoded = try JSONDecoder().decode(
            MacOnDemandStartEnvelope.self,
            from: data
        )
        XCTAssertEqual(decoded, envelope)
        XCTAssertTrue(decoded.isValid)

        XCTAssertFalse(
            MacOnDemandStartEnvelope(
                scenarioID: "  ",
                profileJSON: #"{"ok":true}"#
            ).isValid
        )
        XCTAssertFalse(
            MacOnDemandStartEnvelope(
                scenarioID: "scenario-1",
                profileJSON: ""
            ).isValid
        )
    }

    func testOnDemandFailurePolicyPreservesEnvelopeOnTransientFailures() {
        for code in [
            "line-readiness-transient",
            "anyconnect-tls-dpd-timeout",
            "anyconnect-tls-write-unreachable",
            "anyconnect-tls-read-unreachable",
            ConnectionFailureCode.underlayEgressUnavailable,
            ConnectionFailureCode.providerSessionLost,
            HostUnderlayCaptureFailureReason.pathUnsatisfied.rawValue,
            "network-superseded",
        ] {
            XCTAssertFalse(
                MacOnDemandFailurePolicy.shouldClearEnvelope(
                    startedFromOnDemand: true,
                    code: code
                ),
                "transient code \(code) should keep the On-Demand envelope"
            )
        }
    }

    func testOnDemandFailurePolicyClearsEnvelopeOnTerminalFailuresOnlyWhenOnDemand() {
        for code in [
            "line-readiness-terminal",
            "tailscale-login-required",
            "tailscale-unavailable",
            "prepare-failed",
        ] {
            XCTAssertTrue(
                MacOnDemandFailurePolicy.shouldClearEnvelope(
                    startedFromOnDemand: true,
                    code: code
                ),
                "terminal code \(code) should revoke the On-Demand envelope"
            )
            XCTAssertTrue(
                MacOnDemandFailurePolicy.shouldClearEnvelope(
                    startedFromOnDemand: false,
                    code: code
                ),
                "terminal host and On-Demand starts must both revoke recovery"
            )
        }
    }

    func testContinuityStoreSurvivesNonUserExitAndClearsOnExplicitDisconnect() {
        let suiteName = "MacConnectionContinuityTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertNil(
            MacConnectionContinuityStore.loadDecision(
                activeScenarioID: "scenario-a",
                defaults: defaults
            )
        )

        MacConnectionContinuityStore.recordConnected(
            scenarioID: "scenario-a",
            defaults: defaults
        )
        XCTAssertEqual(
            MacConnectionContinuityStore.loadDecision(
                activeScenarioID: "scenario-a",
                defaults: defaults
            ),
            .reconnect(scenarioID: "scenario-a")
        )
        XCTAssertEqual(
            MacConnectionContinuityStore.loadDecision(
                activeScenarioID: "scenario-b",
                defaults: defaults
            ),
            .reconnectActiveScenario
        )

        MacConnectionContinuityStore.clear(defaults: defaults)
        XCTAssertNil(
            MacConnectionContinuityStore.loadDecision(
                activeScenarioID: "scenario-a",
                defaults: defaults
            )
        )
    }

    func testContinuityStoreDropsCorruptData() {
        let suiteName = "MacConnectionContinuityCorrupt-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(
            Data("not-json".utf8),
            forKey: MacConnectionContinuityStore.storageKey
        )
        XCTAssertNil(
            MacConnectionContinuityStore.loadDecision(
                activeScenarioID: "scenario-a",
                defaults: defaults
            )
        )
        XCTAssertNil(
            defaults.data(forKey: MacConnectionContinuityStore.storageKey)
        )
    }
}
