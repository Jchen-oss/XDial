//go:build harmony && arm64

package main

import "C"

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"strings"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/libbox"
)

// Apply the independently persisted choice to a draft, retaining all unknown
// document fields. Reordering/deleting scenarios must not shift the selection.
func documentAction(raw, action, input string, selection int) (string, error) {
	if len(raw) > 65536 || selection < 0 {
		return "", errors.New("invalid document")
	}
	if action == "import" {
		// Only accept native files. Never trigger subscription fetches here.
		var root map[string]json.RawMessage
		if json.Unmarshal([]byte(raw), &root) != nil || root["outbounds"] == nil {
			return "", errors.New("expected native document")
		}
		p, err := config.ImportProfileDocument([]byte(raw), input)
		if err != nil {
			return "", err
		}
		data, err := json.Marshal(p)
		if err != nil {
			return "", err
		}
		return string(data), nil
	}
	if selection > 0 {
		p, err := config.ParseProfile([]byte(raw))
		if err != nil || selection > len(p.Scenarios) {
			return "", errors.New("invalid selection")
		}
		var root map[string]json.RawMessage
		if err = json.Unmarshal([]byte(raw), &root); err != nil {
			return "", err
		}
		root["active_scenario_id"], _ = json.Marshal(p.Scenarios[selection-1].ID)
		data, err := json.Marshal(root)
		if err != nil {
			return "", err
		}
		raw = string(data)
	}
	switch action {
	case "line", "rule", "saveLine", "saveRule", "deleteLine", "deleteRule":
		collection := "lines"
		if action == "rule" || action == "saveRule" || action == "deleteRule" {
			collection = "rule_sets"
		}
		if action == "line" || action == "rule" {
			return resourceDetail(raw, input, collection)
		}
		return editProfileResource(raw, input, collection, action == "deleteLine" || action == "deleteRule")
	case "offline_rules":
		return libbox.ListOfflineRuleSets(raw, input)
	case "offline_import":
		var item struct{ Base, ID, Key, Data string }
		if json.Unmarshal([]byte(input), &item) != nil {
			return "", errors.New("invalid import")
		}
		data, err := base64.StdEncoding.DecodeString(item.Data)
		if err != nil || len(data) == 0 || len(data) > 1<<20 {
			return "", errors.New("invalid data")
		}
		return "ok", libbox.ImportOfflineRuleSet(raw, item.ID, item.Key, item.Base, data)
	case "view":
		return homeView(raw, input)
	case "account":
		return editAccount(raw, input)
	case "pick", "pickNetwork":
		p, err := config.ParseProfile([]byte(raw))
		if err != nil {
			return "", err
		}
		scenarios, err := json.Marshal(p.Scenarios)
		if err != nil {
			return "", err
		}
		if action == "pickNetwork" {
			var seen struct{ SSID, Country string }
			if json.Unmarshal([]byte(input), &seen) != nil {
				return "", errors.New("invalid network facts")
			}
			var doc struct {
				Regions map[string]string `json:"region_scenarios"`
			}
			if json.Unmarshal([]byte(raw), &doc) != nil {
				return "", errors.New("invalid region map")
			}
			regions, _ := json.Marshal(doc.Regions)
			pick, err := libbox.PickScenario(string(scenarios), string(regions), seen.SSID, seen.Country)
			if err == nil && pick == "null" && len(doc.Regions) > 0 && seen.Country == "" {
				return `{"needs_country":true}`, nil
			}
			return pick, err
		}
		return libbox.PickScenario(string(scenarios), "{}", input, "")
	case "wifi":
		var cmd struct {
			ID, SSIDs string
			Countries *string
		}
		if json.Unmarshal([]byte(input), &cmd) != nil {
			return "", errors.New("invalid conditions")
		}
		if cmd.Countries != nil {
			return libbox.UpdateScenarioConditions(raw, cmd.ID, cmd.SSIDs, *cmd.Countries)
		}
		current, err := libbox.ScenarioConditions(raw, cmd.ID)
		if err != nil {
			return "", err
		}
		var c struct{ Countries []string }
		if err = json.Unmarshal([]byte(current), &c); err != nil {
			return "", err
		}
		return libbox.UpdateScenarioConditions(raw, cmd.ID, cmd.SSIDs, strings.Join(c.Countries, "\n"))
	case "edit":
		return libbox.EditScenario(raw, input)
	case "export":
		return libbox.ExportProfile(raw)
	}
	return "", errors.New("unknown action")
}

//export XDialDocument
func XDialDocument(raw, action, input *C.char, selection C.int) *C.char {
	out, err := documentAction(C.GoString(raw), C.GoString(action), C.GoString(input), int(selection))
	if err != nil {
		return nil
	}
	return C.CString(out)
}
