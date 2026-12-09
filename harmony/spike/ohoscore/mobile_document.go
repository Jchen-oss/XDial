package main

import (
	"encoding/json"
	"errors"
	"net/url"
	"strings"

	"github.com/kafeifei/xdial/core/config"
)

const mobileFormat = "xdial-mobile-configuration"

type mobileEnvelope struct {
	Format           string          `json:"format"`
	Version          int             `json:"schema_version"`
	Credentials      bool            `json:"contains_credentials"`
	SubscriptionURLs bool            `json:"contains_subscription_urls"`
	Profile          json.RawMessage `json:"profile"`
}

func importDocument(raw, namespace string) (*config.Profile, error) {
	var env mobileEnvelope
	if err := json.Unmarshal([]byte(raw), &env); err != nil {
		return nil, err
	}
	if env.Format != "" || env.Profile != nil {
		if env.Format != mobileFormat || env.Version != 1 || len(env.Profile) == 0 {
			return nil, errors.New("unsupported mobile configuration")
		}
		raw = string(env.Profile)
	}
	return config.ImportProfileDocument([]byte(raw), namespace)
}

func publicServer(raw string) string {
	if !strings.ContainsAny(raw, "@/?#") {
		return raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" || u.Scheme == "" {
		return ""
	}
	return u.Scheme + "://" + u.Host
}

func clearRuleSources(rules []config.RuleSet) {
	for i := range rules {
		r := &rules[i]
		if r.Type == config.RuleSetTypeURL {
			r.Enabled = false
		}
		r.URL = ""
		clearRuleSources(r.Conditions)
	}
}

func mobileExport(raw string) (string, error) {
	p, err := config.ParseProfile([]byte(raw))
	if err != nil {
		return "", err
	}
	// The Harmony importer accepts flattened Profiles. Never discard a subscription silently.
	if len(p.Subscriptions) != 0 {
		return "", errors.New("nested subscriptions require migration")
	}
	clearRuleSources(p.RuleSets)
	p.ImportWarnings = nil
	for i := range p.Lines {
		l := &p.Lines[i]
		l.NativeOptions = nil
		l.GroupURL, l.VPNUsername, l.VPNPassword, l.TailscaleAuthKey = "", "", "", ""
		l.AnyTLSPassword, l.SSPass, l.TrojanPassword, l.VMessUUID = "", "", "", ""
		l.VPNServer, l.AnyTLSServer = publicServer(l.VPNServer), publicServer(l.AnyTLSServer)
		l.SSServer, l.TrojanServer, l.VMessServer = publicServer(l.SSServer), publicServer(l.TrojanServer), publicServer(l.VMessServer)
	}
	// The iOS schema requires a subscriptions array even in a standalone Profile.
	body, err := json.Marshal(struct {
		*config.Profile
		Subscriptions []config.Subscription `json:"subscriptions"`
	}{p, []config.Subscription{}})
	if err != nil {
		return "", err
	}
	data, err := json.MarshalIndent(mobileEnvelope{Format: mobileFormat, Version: 1, Profile: body}, "", "  ")
	return string(data), err
}
