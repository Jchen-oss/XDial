package main

import "C"

import (
	"encoding/base64"
	"encoding/json"
	"fmt"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/libbox"
	"github.com/kafeifei/xdial/core/mobile"
)

//export xd_profile
func xd_profile(operation, data, argument *C.char) *C.char {
	raw, arg := C.GoString(data), C.GoString(argument)
	switch C.GoString(operation) {
	case "offline_rules":
		return result(libbox.ListOfflineRuleSets(raw, arg))
	case "offline_import":
		var input struct{ Base, ID, Key, Data string }
		if err := json.Unmarshal([]byte(arg), &input); err != nil {
			return result("", err)
		}
		content, err := base64.StdEncoding.DecodeString(input.Data)
		if err != nil {
			return result("", err)
		}
		return result("", libbox.ImportOfflineRuleSet(raw, input.ID, input.Key, input.Base, content))
	case "line_edit":
		return result(editProfileResource(raw, arg, "lines", false))
	case "rule_edit":
		return result(editProfileResource(raw, arg, "rule_sets", false))
	case "line_delete":
		return result(editProfileResource(raw, arg, "lines", true))
	case "rule_delete":
		return result(editProfileResource(raw, arg, "rule_sets", true))
	case "vpn_account":
		var input struct{ ID, Username, Password string }
		if json.Unmarshal([]byte(arg), &input) != nil || input.ID == "" || (input.Username == "") != (input.Password == "") {
			return result("", fmt.Errorf("invalid account"))
		}
		var doc struct{ Lines []map[string]json.RawMessage }
		if err := json.Unmarshal([]byte(raw), &doc); err != nil {
			return result("", err)
		}
		for _, line := range doc.Lines {
			var id, kind string
			if json.Unmarshal(line["id"], &id) != nil || json.Unmarshal(line["type"], &kind) != nil || id != input.ID || kind != "vpn" {
				continue
			}
			line["vpn_username"], _ = json.Marshal(input.Username)
			line["vpn_password"], _ = json.Marshal(input.Password)
			var root map[string]json.RawMessage
			if err := json.Unmarshal([]byte(raw), &root); err != nil {
				return result("", err)
			}
			root["lines"], _ = json.Marshal(doc.Lines)
			b, err := json.Marshal(root)
			return result(string(b), err)
		}
		return result("", fmt.Errorf("VPN line unavailable"))
	case "scene_view":
		return result(libbox.ScenarioEditor(raw, arg))
	case "scene_edit":
		return result(libbox.EditScenario(raw, arg))
	case "scene_conditions":
		return result(libbox.ScenarioConditions(raw, arg))
	case "scene_conditions_edit":
		var edit struct{ ID, SSIDs, Countries string }
		if err := json.Unmarshal([]byte(arg), &edit); err != nil {
			return result("", fmt.Errorf("invalid conditions"))
		}
		return result(libbox.UpdateScenarioConditions(raw, edit.ID, edit.SSIDs, edit.Countries))
	case "auto_pick":
		return result(mobile.AutoPickScenario(raw, arg))
	case "export":
		return result(mobileExport(raw))
	case "import":
		profile, err := importDocument(raw, arg)
		if err != nil {
			return result("", err)
		}
		encoded, err := json.Marshal(profile)
		if err != nil {
			return result("", err)
		}
		return result(string(encoded), libbox.ValidateProfileDocument(string(encoded)))
	case "select":
		controller, err := libbox.NewScenarioController(raw, "{}", false)
		if err != nil {
			return result("", err)
		}
		state, err := controller.SelectScenario(arg)
		if err != nil {
			return result("", err)
		}
		var selection struct{ Pending *struct{ Token int64 } }
		if err := json.Unmarshal([]byte(state), &selection); err != nil {
			return result("", err)
		}
		if selection.Pending != nil {
			raw, err = controller.ProfileForProposal(selection.Pending.Token)
			if err != nil {
				return result("", err)
			}
		}
		p, err := config.ParseProfile([]byte(raw))
		if err != nil {
			return result("", err)
		}
		s := p.ActiveScenario()
		if s == nil {
			return result("", fmt.Errorf("缺少活动场景"))
		}
		ids := []string{s.DefaultLineID}
		for _, b := range s.Bindings {
			if r := p.FindRuleSet(b.RuleSetID); r != nil && r.Enabled {
				ids = append(ids, b.LineID)
			}
		}
		for _, id := range ids {
			if line := p.FindLine(id); line != nil && line.Enabled && line.Type != config.LineTypeDirect && line.Type != config.LineTypeShadowsocks && line.Type != config.LineTypeVPN {
				return result("", fmt.Errorf("当前鸿蒙版本不支持活动线路类型 %s", line.Type))
			}
		}
		return result(raw, nil)
	}
	return result("", fmt.Errorf("unknown profile operation"))
}
