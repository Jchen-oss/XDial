import XCTest

final class ScenarioSelectionReasonTests: XCTestCase {
    private let regions = ["CN": "domestic", "HK": "hongkong", "*": "overseas"]
    private let scenarios = ["domestic", "hongkong", "overseas"]

    private func resolve(
        ssid: String? = nil,
        surveying: Bool = false,
        country: String? = nil,
        failed: Bool = false,
        regions: [String: String]? = nil,
        scenarios: [String]? = nil
    ) -> ScenarioSelectionReason {
        ScenarioSelectionReason.resolve(
            matchedSSID: ssid,
            surveying: surveying,
            exitCountry: country,
            surveyFailed: failed,
            regionScenarios: regions ?? self.regions,
            scenarioIDs: scenarios ?? self.scenarios
        )
    }

    func testRegisteredWiFiWinsOverEveryRegionState() {
        XCTAssertEqual(resolve(ssid: "Office", surveying: true, country: "CN", failed: true), .wifi("Office"))
    }

    func testRunningCheckIsReportedAsChecking() {
        XCTAssertEqual(resolve(surveying: true), .checking)
        XCTAssertEqual(resolve(surveying: true, regions: [:]), .checking)
    }

    func testKnownExitUsesTheRegionRuleOrTheOtherRegionsFallback() {
        XCTAssertEqual(resolve(country: "cn"), .exit(country: "CN"))
        XCTAssertEqual(resolve(country: "NZ"), .exit(country: "NZ"))
    }

    func testKnownExitWithoutAScenarioIsNotAnUnrecognizedNetwork() {
        XCTAssertEqual(resolve(country: "NZ", regions: ["CN": "domestic"]), .exitWithoutScenario(country: "NZ"))
        XCTAssertEqual(resolve(country: "NZ", scenarios: ["domestic", "hongkong"]),
                       .exitWithoutScenario(country: "NZ"))
    }

    /// A build without the preset has no region rules and never checks the exit.
    func testNoRegionRulesIsNotAFailedCheck() {
        XCTAssertEqual(resolve(regions: [:]), .noRule)
        XCTAssertEqual(resolve(failed: true, regions: [:]), .noRule)
    }

    /// Region rules naming only another Profile's Scenarios cannot pick here either.
    func testRulesForAnotherProfileAreNoRule() {
        XCTAssertEqual(resolve(scenarios: ["personal"]), .noRule)
    }

    /// Connecting, switching or launch synchronization defer the lookup; nothing failed yet.
    func testDeferredLookupIsStillChecking() {
        XCTAssertEqual(resolve(), .checking)
    }

    func testOnlyALookupWithoutAnAnswerIsUndetermined() {
        XCTAssertEqual(resolve(failed: true), .undetermined)
    }

    func testRegionRulesApplyOnlyToScenariosOfThisProfile() {
        XCTAssertTrue(ScenarioAutoDecision.regionRulesApply(regionScenarios: regions, scenarioIDs: ["overseas"]))
        XCTAssertFalse(ScenarioAutoDecision.regionRulesApply(regionScenarios: regions, scenarioIDs: ["personal"]))
        XCTAssertFalse(ScenarioAutoDecision.regionRulesApply(regionScenarios: [:], scenarioIDs: scenarios))
    }
}
