package mobile

import (
	"encoding/json"
	"fmt"
)

// AutoPickScenario applies the shared policy (PickScenario) to a saved profile
// without any network IO. The host supplies the observed Wi-Fi name and, only
// after needs_country was reported, the exit country.
//
//	observation: {"ssid":"...","country":"JP"}
//	result:      {"scenario_id":"...","reason":"wifi|country","needs_country":false}
//
// scenario_id is empty when nothing applies. needs_country is true only when
// the Wi-Fi name matched no scenario while a region mapping exists, so a host
// never probes the network when that cannot change the decision.
func AutoPickScenario(profileJSON, observationJSON string) (string, error) {
	var seen struct {
		SSID    string `json:"ssid"`
		Country string `json:"country"`
	}
	if err := json.Unmarshal([]byte(observationJSON), &seen); err != nil {
		return "", fmt.Errorf("invalid observation")
	}
	var root struct {
		Scenarios json.RawMessage   `json:"scenarios"`
		Regions   map[string]string `json:"region_scenarios"`
	}
	if err := json.Unmarshal([]byte(profileJSON), &root); err != nil {
		return "", fmt.Errorf("invalid profile")
	}
	scenarios := string(root.Scenarios)
	if scenarios == "" || scenarios == "null" {
		scenarios = "[]"
	}
	regions := []byte("{}")
	if len(root.Regions) != 0 {
		regions, _ = json.Marshal(root.Regions)
	}
	decode := func(raw string) (*scenarioPick, error) {
		var pick *scenarioPick
		return pick, json.Unmarshal([]byte(raw), &pick)
	}
	raw, err := PickScenario(scenarios, "{}", seen.SSID, "")
	if err != nil {
		return "", err
	}
	pick, err := decode(raw)
	if err != nil {
		return "", err
	}
	needsCountry := false
	if pick == nil && len(root.Regions) != 0 {
		if seen.Country == "" {
			needsCountry = true
		} else if raw, err = PickScenario(scenarios, string(regions), seen.SSID, seen.Country); err != nil {
			return "", err
		} else if pick, err = decode(raw); err != nil {
			return "", err
		}
	}
	out := struct {
		ScenarioID   string `json:"scenario_id"`
		Reason       string `json:"reason"`
		NeedsCountry bool   `json:"needs_country"`
	}{NeedsCountry: needsCountry}
	if pick != nil {
		out.ScenarioID, out.Reason = pick.ScenarioID, pick.Reason
	}
	data, err := json.Marshal(out)
	return string(data), err
}
