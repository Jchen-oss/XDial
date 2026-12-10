package mobile

import (
	"encoding/json"
	"testing"
)

const autoPickProfile = `{"scenarios":[
 {"id":"office","name":"Office","match_ssids":["Corp-WiFi"]},
 {"id":"home","name":"Home"},
 {"id":"abroad","name":"Abroad"}],
 "region_scenarios":{"JP":"abroad","*":"home"}}`

type autoPickResult struct {
	ScenarioID   string `json:"scenario_id"`
	Reason       string `json:"reason"`
	NeedsCountry bool   `json:"needs_country"`
}

func autoPick(t *testing.T, profile, observation string) autoPickResult {
	t.Helper()
	raw, err := AutoPickScenario(profile, observation)
	if err != nil {
		t.Fatal(err)
	}
	var out autoPickResult
	if err = json.Unmarshal([]byte(raw), &out); err != nil {
		t.Fatal(err)
	}
	return out
}

func TestAutoPickWifiWinsWithoutCountry(t *testing.T) {
	got := autoPick(t, autoPickProfile, `{"ssid":" Corp-WiFi ","country":"JP"}`)
	if got.ScenarioID != "office" || got.Reason != "wifi" || got.NeedsCountry {
		t.Fatalf("got %+v", got)
	}
}

func TestAutoPickAsksForCountryOnlyWhenItCanDecide(t *testing.T) {
	if got := autoPick(t, autoPickProfile, `{"ssid":"Cafe","country":""}`); !got.NeedsCountry || got.ScenarioID != "" {
		t.Fatalf("got %+v", got)
	}
	noRegions := `{"scenarios":[{"id":"office","name":"Office","match_ssids":["Corp-WiFi"]},{"id":"home","name":"Home"}]}`
	if got := autoPick(t, noRegions, `{"ssid":"Cafe","country":""}`); got.NeedsCountry || got.ScenarioID != "" {
		t.Fatalf("no region map must not ask for a country: %+v", got)
	}
}

func TestAutoPickCountryWildcardAndMissingTarget(t *testing.T) {
	if got := autoPick(t, autoPickProfile, `{"ssid":"Cafe","country":"jp"}`); got.ScenarioID != "abroad" || got.Reason != "country" {
		t.Fatalf("got %+v", got)
	}
	if got := autoPick(t, autoPickProfile, `{"ssid":"","country":"CN"}`); got.ScenarioID != "home" || got.Reason != "country" {
		t.Fatalf("wildcard: %+v", got)
	}
	dangling := `{"scenarios":[{"id":"home","name":"Home"}],"region_scenarios":{"JP":"deleted"}}`
	if got := autoPick(t, dangling, `{"ssid":"","country":"JP"}`); got.ScenarioID != "" {
		t.Fatalf("a deleted target must not fall back to another scenario: %+v", got)
	}
}

func TestAutoPickRejectsBadInput(t *testing.T) {
	if _, err := AutoPickScenario(autoPickProfile, `not json`); err == nil {
		t.Fatal("bad observation accepted")
	}
	if _, err := AutoPickScenario(`nope`, `{}`); err == nil {
		t.Fatal("bad profile accepted")
	}
}
