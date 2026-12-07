package config

import (
	"encoding/json"
	"testing"
)

func TestNEEmitsLineOwnedResolveAndFlowAddressCorrectionForVPNAndProxy(t *testing.T) {
	t.Run("domestic VPN scenario corrects VPN bindings and default without touching Direct", func(t *testing.T) {
		p := &Profile{
			Lines: []Line{
				{ID: "direct", Name: "直连", Type: LineTypeDirect, Enabled: true},
				{ID: "corp-vpn", Name: "公司 VPN", Type: LineTypeVPN, Enabled: true, VPNServer: "vpn.example.com:443", VPNUsername: "u"},
			},
			RuleSets: []RuleSet{
				{
					ID:      "intranet",
					Name:    "内网",
					Type:    RuleSetTypeManual,
					Enabled: true,
					Domains: []string{"corp.example"},
					CIDRs:   []string{"10.0.0.0/8"},
				},
				{
					ID:               "cn-domains",
					Name:             "中国域名",
					Type:             RuleSetTypeURL,
					Enabled:          true,
					URL:              "https://rules.example/geosite-cn.srs",
					Format:           "binary",
					RuntimeMatchKind: RuleSetMatchDomain,
				},
				{
					ID:               "cn-ips",
					Name:             "中国 IP",
					Type:             RuleSetTypeURL,
					Enabled:          true,
					URL:              "https://rules.example/geoip-cn.srs",
					Format:           "binary",
					RuntimeMatchKind: RuleSetMatchIP,
				},
			},
			Scenarios: []Scenario{{
				ID:   "domestic",
				Name: "在国内",
				Bindings: []RuleBinding{
					{RuleSetID: "intranet", LineID: "corp-vpn"},
					{RuleSetID: "cn-domains", LineID: "direct"},
					{RuleSetID: "cn-ips", LineID: "direct"},
				},
				DefaultLineID: "corp-vpn",
			}},
			ActiveScenarioID: "domestic",
		}

		raw, err := GenerateSingBoxFor(p, 0, "", PlatformNE, t.TempDir())
		if err != nil {
			t.Fatalf("GenerateSingBoxFor: %v", err)
		}
		var cfg SingBoxConfig
		if err := json.Unmarshal(raw, &cfg); err != nil {
			t.Fatalf("unmarshal: %v", err)
		}
		rules := invObjectArray(cfg.Route["rules"])

		// Expect:
		// 0: sniff
		// 1: hijack-dns
		// 2: resolve intranet -> xdial-anyconnect-dns, ipv4_only, xdial_correct_flow_address=true
		// 3: route intranet -> vpn
		// 4: route cn-domains -> direct (no resolve)
		// 5: route cn-ips -> direct (no resolve)
		// 6: default resolve -> xdial-anyconnect-dns, ipv4_only, xdial_correct_flow_address=true
		if len(rules) != 7 {
			t.Fatalf("unexpected NE route rules count=%d: %s", len(rules), invPretty(rules))
		}
		intranetResolve := rules[2]
		if intranetResolve["action"] != "resolve" ||
			intranetResolve["server"] != transparentEnterpriseDNSTag ||
			intranetResolve["strategy"] != "ipv4_only" ||
			intranetResolve[transparentFlowAddressCorrectionKey] != true {
			t.Fatalf("intranet resolve rule mismatch: %v", intranetResolve)
		}
		if rules[3]["outbound"] != "vpn" {
			t.Fatalf("expected intranet route rule right after resolve, got %v", rules[3])
		}
		if rules[4]["rule_set"] != "ruleset-cn-domains" || rules[4]["outbound"] != "direct" {
			t.Fatalf("cn-domains must route directly without resolve, got %v", rules[4])
		}
		if rules[5]["rule_set"] != "ruleset-cn-ips" || rules[5]["outbound"] != "direct" {
			t.Fatalf("cn-ips must route directly without resolve, got %v", rules[5])
		}
		defaultResolve := rules[6]
		if defaultResolve["action"] != "resolve" ||
			defaultResolve["server"] != transparentEnterpriseDNSTag ||
			defaultResolve["strategy"] != "ipv4_only" ||
			defaultResolve[transparentFlowAddressCorrectionKey] != true {
			t.Fatalf("default VPN resolve rule mismatch: %v", defaultResolve)
		}
	})

	t.Run("proxy binding corrects via proxy DoH while direct default omits default resolve", func(t *testing.T) {
		p := &Profile{
			Lines: []Line{
				{ID: "direct", Name: "直连", Type: LineTypeDirect, Enabled: true},
				{
					ID: "hk", Name: "香港", Type: LineTypeTrojan, Enabled: true,
					TrojanServer: "hk.example.com", TrojanPort: 443,
					TrojanPassword: "secret", TrojanSNI: "hk.example.com",
				},
			},
			RuleSets: []RuleSet{
				{
					ID:               "overseas-domains",
					Name:             "海外域名",
					Type:             RuleSetTypeURL,
					Enabled:          true,
					URL:              "https://rules.example/overseas.srs",
					Format:           "binary",
					RuntimeMatchKind: RuleSetMatchDomain,
				},
			},
			Scenarios: []Scenario{{
				ID:   "daily",
				Name: "日常",
				Bindings: []RuleBinding{
					{RuleSetID: "overseas-domains", LineID: "hk"},
				},
				DefaultLineID: "direct",
			}},
			ActiveScenarioID: "daily",
		}

		raw, err := GenerateSingBoxFor(p, 0, "", PlatformNE, t.TempDir())
		if err != nil {
			t.Fatalf("GenerateSingBoxFor: %v", err)
		}
		var cfg SingBoxConfig
		if err := json.Unmarshal(raw, &cfg); err != nil {
			t.Fatalf("unmarshal: %v", err)
		}
		rules := invObjectArray(cfg.Route["rules"])
		if len(rules) != 4 {
			t.Fatalf("expected sniff, hijack-dns, overseas resolve, overseas route; got %s", invPretty(rules))
		}
		proxyResolve := rules[2]
		wantProxyDNS := desktopProxyDNSTag("proxy-hk")
		if proxyResolve["action"] != "resolve" ||
			proxyResolve["rule_set"] != "ruleset-overseas-domains" ||
			proxyResolve["server"] != wantProxyDNS ||
			proxyResolve[transparentFlowAddressCorrectionKey] != true {
			t.Fatalf("proxy resolve rule mismatch: %v", proxyResolve)
		}
		if _, hasStrategy := proxyResolve["strategy"]; hasStrategy {
			t.Fatalf("dual-stack proxy resolve must not force strategy: %v", proxyResolve)
		}
		if rules[3]["outbound"] != "proxy-hk" {
			t.Fatalf("expected proxy route right after resolve, got %v", rules[3])
		}
		// Ensure the direct fetch-line resolver (xdial-direct-dns) is registered
		// in dns.servers so post-connect RefreshRuleSet can resolve rule URLs.
		foundDirectDNS := false
		for _, srv := range invObjectArray(cfg.DNS["servers"]) {
			if srv["tag"] == MobileDirectDNSTag {
				foundDirectDNS = true
			}
		}
		if !foundDirectDNS {
			t.Fatalf("expected %s in dns.servers for URL rule-set refresh: %v", MobileDirectDNSTag, cfg.DNS["servers"])
		}
	})

	t.Run("subscription domain rules correct non-direct targets without touching DIRECT or REJECT", func(t *testing.T) {
		p := &Profile{
			Lines: []Line{
				{ID: "direct", Name: "直连", Type: LineTypeDirect, Enabled: true},
			},
			Subscriptions: []Subscription{{
				ID: "sub1", Name: "主订阅", Enabled: true, Strategy: "selector",
				Lines: []Line{{
					ID: "n1", Name: "HK", Type: LineTypeTrojan, Enabled: true,
					TrojanServer: "hk.example.com", TrojanPort: 443,
					TrojanPassword: "secret", TrojanSNI: "hk.example.com",
				}},
				Rules: []SubscriptionRule{
					{Type: "DOMAIN-SUFFIX", Value: "stream.example", Group: "__default__"},
					{Type: "DOMAIN-SUFFIX", Value: "local.example", Group: "DIRECT"},
					{Type: "DOMAIN-SUFFIX", Value: "ads.example", Group: "REJECT"},
				},
			}},
			Scenarios: []Scenario{{
				ID:                    "sub",
				Name:                  "订阅",
				DefaultSubscriptionID: "sub1",
			}},
			ActiveScenarioID: "sub",
		}

		raw, err := GenerateSingBoxFor(p, 0, "", PlatformNE, t.TempDir())
		if err != nil {
			t.Fatalf("GenerateSingBoxFor: %v", err)
		}
		var cfg SingBoxConfig
		if err := json.Unmarshal(raw, &cfg); err != nil {
			t.Fatalf("unmarshal: %v", err)
		}
		rules := invObjectArray(cfg.Route["rules"])
		wantSubDNS := desktopProxyDNSTag("sub-sub1")
		var sawStreamResolve, sawDirectResolve, sawRejectResolve, sawDefaultResolve bool
		for _, rule := range rules {
			if rule["action"] != "resolve" {
				continue
			}
			domains := invStrings(rule["domain_suffix"])
			if len(domains) == 0 {
				if rule["server"] == wantSubDNS && rule[transparentFlowAddressCorrectionKey] == true {
					sawDefaultResolve = true
				}
				continue
			}
			switch domains[0] {
			case "stream.example":
				if rule["server"] == wantSubDNS && rule[transparentFlowAddressCorrectionKey] == true {
					sawStreamResolve = true
				}
			case "local.example":
				sawDirectResolve = true
			case "ads.example":
				sawRejectResolve = true
			}
		}
		if !sawStreamResolve || !sawDefaultResolve {
			t.Fatalf("expected stream and default resolves for subscription NE config: %s", invPretty(rules))
		}
		if sawDirectResolve || sawRejectResolve {
			t.Fatalf("DIRECT and REJECT subscription rules must not emit resolve actions: %s", invPretty(rules))
		}
	})
}
