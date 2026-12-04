import Foundation

/// Why the home screen keeps or picks the current Scenario while automatic selection is on.
/// Only a lookup that ran and gave no answer is "unrecognized": a network with no rule to
/// judge it by, a check still waiting for the connection, and a known exit country without
/// a Scenario for it all say what actually happened.
enum ScenarioSelectionReason: Equatable {
    /// The current Wi-Fi is registered to a Scenario.
    case wifi(String)
    /// The exit-country check is running, or waits for the connection to settle.
    case checking
    /// The network exit picked a Scenario.
    case exit(country: String)
    /// The exit country is known, but no Scenario of this Profile is set for it.
    case exitWithoutScenario(country: String)
    /// Neither the Wi-Fi nor any region rule applies to this Profile's Scenarios.
    case noRule
    /// Region rules apply, and the exit-country lookup ran without an answer.
    case undetermined

    static func resolve(
        matchedSSID: String?,
        surveying: Bool,
        exitCountry: String?,
        surveyFailed: Bool,
        regionScenarios: [String: String],
        scenarioIDs: [String]
    ) -> Self {
        if let matchedSSID { return .wifi(matchedSSID) }
        if surveying { return .checking }
        if let exitCountry {
            let code = exitCountry.uppercased()
            let pick = ScenarioAutoDecision.regionPick(
                countryCode: code, regionScenarios: regionScenarios, scenarioIDs: scenarioIDs
            )
            return pick == nil ? .exitWithoutScenario(country: code) : .exit(country: code)
        }
        guard ScenarioAutoDecision.regionRulesApply(regionScenarios: regionScenarios, scenarioIDs: scenarioIDs) else {
            return .noRule
        }
        return surveyFailed ? .undetermined : .checking
    }
}
