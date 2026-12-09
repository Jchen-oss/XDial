package main

import "C"

import (
	"encoding/json"
	"fmt"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/libbox"
)

//export xd_profile
func xd_profile(operation, data, argument *C.char) *C.char {
	raw, arg := C.GoString(data), C.GoString(argument)
	switch C.GoString(operation) {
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
			if line := p.FindLine(id); line != nil && line.Enabled && line.Type != config.LineTypeDirect && line.Type != config.LineTypeShadowsocks {
				return result("", fmt.Errorf("当前鸿蒙版本不支持活动线路类型 %s", line.Type))
			}
		}
		return result(raw, nil)
	}
	return result("", fmt.Errorf("unknown profile operation"))
}
