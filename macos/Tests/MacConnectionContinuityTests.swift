import XCTest

final class MacConnectionContinuityTests: XCTestCase {
    func testOnDemandPolicyRequiresDisarmWhenEnabledOrRulesRemain() {
        XCTAssertFalse(
            TransparentProxyOnDemandPolicy.needsDisarm(
                isOnDemandEnabled: false,
                onDemandRuleCount: 0
            )
        )
        XCTAssertTrue(
            TransparentProxyOnDemandPolicy.needsDisarm(
                isOnDemandEnabled: true,
                onDemandRuleCount: 0
            )
        )
        XCTAssertTrue(
            TransparentProxyOnDemandPolicy.needsDisarm(
                isOnDemandEnabled: false,
                onDemandRuleCount: 1
            )
        )
        XCTAssertTrue(
            TransparentProxyOnDemandPolicy.needsDisarm(
                isOnDemandEnabled: true,
                onDemandRuleCount: 2
            )
        )
    }

    func testOnDemandPolicyStopsOnlyOrphanedConnectingOrReassertingSessionAfterDisarm() {
        let shouldStopStates: [TransparentProxyManagerCandidateState] = [
            .connecting,
            .reasserting,
        ]
        for state in shouldStopStates {
            XCTAssertTrue(
                TransparentProxyOnDemandPolicy.shouldStopOrphanedSessionAfterDisarm(
                    disarmedStaleOnDemand: true,
                    hasActiveHostStartAttempt: false,
                    sessionState: state
                ),
                "stale On-Demand \(state) without host start attempt should be stopped"
            )
            XCTAssertFalse(
                TransparentProxyOnDemandPolicy.shouldStopOrphanedSessionAfterDisarm(
                    disarmedStaleOnDemand: false,
                    hasActiveHostStartAttempt: false,
                    sessionState: state
                )
            )
            XCTAssertFalse(
                TransparentProxyOnDemandPolicy.shouldStopOrphanedSessionAfterDisarm(
                    disarmedStaleOnDemand: true,
                    hasActiveHostStartAttempt: true,
                    sessionState: state
                )
            )
        }

        let preserveStates: [TransparentProxyManagerCandidateState] = [
            .connected,
            .disconnecting,
            .disconnected,
            .invalid,
            .unknown,
        ]
        for state in preserveStates {
            XCTAssertFalse(
                TransparentProxyOnDemandPolicy.shouldStopOrphanedSessionAfterDisarm(
                    disarmedStaleOnDemand: true,
                    hasActiveHostStartAttempt: false,
                    sessionState: state
                ),
                "state \(state) must not be force-stopped during On-Demand disarm"
            )
        }
    }

    func testOnDemandPolicyProbesDisarmOnlyOnRequiresConnectionUnderlayFailure() {
        XCTAssertTrue(
            TransparentProxyOnDemandPolicy.shouldProbePreferencesToDisarmOnUnderlayFailure(
                pathStatus: "requires-connection"
            )
        )
        for status in [nil, "", "unsatisfied", "satisfied", "unknown"] {
            XCTAssertFalse(
                TransparentProxyOnDemandPolicy.shouldProbePreferencesToDisarmOnUnderlayFailure(
                    pathStatus: status
                )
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
