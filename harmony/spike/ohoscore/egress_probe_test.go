package main

import (
	"slices"
	"testing"

	"github.com/kafeifei/xdial/core/config"
)

func TestEgressProbeTargetsOnlyActiveTrafficLines(t *testing.T) {
	profile := &config.Profile{
		Lines: []config.Line{
			{ID: "office", Type: config.LineTypeVPN, Enabled: true},
			{ID: "proxy", Type: config.LineTypeShadowsocks, Enabled: true, SSServer: "ss.example.invalid", SSPort: 8388, SSMethod: "aes-256-gcm", SSPass: "fixture"},
			{ID: "inactive", Type: config.LineTypeShadowsocks, Enabled: true, SSServer: "ss.example.invalid", SSPort: 8388, SSMethod: "aes-256-gcm", SSPass: "fixture"},
		},
		RuleSets: []config.RuleSet{
			{ID: "work", Type: config.RuleSetTypeManual, Enabled: true, Domains: []string{"example.invalid"}},
			{ID: "proxy-rules", Type: config.RuleSetTypeManual, Enabled: true, Domains: []string{"example.net"}},
			{ID: "off", Type: config.RuleSetTypeManual, Domains: []string{"example.org"}},
		},
		Scenarios: []config.Scenario{
			{ID: "work", DefaultLineID: "direct", Bindings: []config.RuleBinding{
				{RuleSetID: "work", LineID: "office"},
				{RuleSetID: "proxy-rules", LineID: "proxy"},
				{RuleSetID: "off", LineID: "inactive"},
			}},
			{ID: "other", DefaultLineID: "inactive"},
		},
		ActiveScenarioID: "work",
	}
	got, err := egressProbeTargets(profile)
	if err != nil {
		t.Fatal(err)
	}
	want := []egressProbeTarget{
		{tag: "vpn", kind: config.LineTypeVPN},
		{tag: "proxy-proxy", kind: config.LineTypeShadowsocks},
		{tag: "direct", kind: config.LineTypeDirect},
	}
	if !slices.Equal(got, want) {
		t.Fatalf("targets = %+v, want %+v", got, want)
	}
}
