//go:build harmony && arm64

package main

import (
	"encoding/json"
	"errors"
	"strings"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/libbox"
)

type homeScene struct {
	Icon    string `json:"icon"`
	Target  string `json:"target"`
	Rules   int    `json:"count"`
	Account string `json:"account"`
}
type homeAccount struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	User string `json:"user"`
}

// Keep protocol secrets and matching conditions out of the page model.
func homeView(raw, id string) (string, error) {
	editor, err := libbox.ScenarioEditor(raw, id)
	if err != nil {
		return "", err
	}
	var view map[string]json.RawMessage
	if err = json.Unmarshal([]byte(editor), &view); err != nil {
		return "", err
	}
	p, err := config.ParseProfile([]byte(raw))
	if err != nil {
		return "", err
	}
	// List projections include labels and counts, never credentials or source URLs.
	for _, group := range []string{"lines", "rules"} {
		var rows []map[string]any
		if err = json.Unmarshal(view[group], &rows); err != nil {
			return "", err
		}
		for _, row := range rows {
			key, _ := row["id"].(string)
			if group == "lines" {
				row["type"] = "direct"
				if l := p.FindLine(key); l != nil {
					row["type"] = l.Type
				}
			} else if rule := p.FindRuleSet(key); rule != nil {
				row["type"] = rule.Type
				row["domains"] = len(rule.Domains)
				row["cidrs"] = len(rule.CIDRs)
			}
		}
		view[group], _ = json.Marshal(rows)
	}
	accounts := []homeAccount{}
	for _, l := range p.Lines {
		if l.Type != config.LineTypeVPN || !l.Enabled {
			continue
		}
		account := homeAccount{ID: l.ID, Name: l.Name}
		if l.VPNPassword != "" {
			account.User = l.VPNUsername
		}
		accounts = append(accounts, account)
	}
	cards := []homeScene{}
	for _, s := range p.Scenarios {
		card := homeScene{Icon: s.Icon, Target: s.DefaultLineID}
		if line := p.FindLine(s.DefaultLineID); line != nil {
			if line.Name != "" {
				card.Target = line.Name
			}
			if line.Type == config.LineTypeDirect && line.Name == "" {
				card.Target = "直连"
			}
			if card.Icon == "" && line.Type != config.LineTypeDirect {
				card.Icon = "regional"
			}
		} else if s.DefaultLineID == "direct" {
			card.Target = "直连"
		}
		for _, b := range s.Bindings {
			if rule := p.FindRuleSet(b.RuleSetID); rule != nil && rule.Enabled && b.LineID != s.DefaultLineID &&
				b.RuleSetID != "xdial-connectivity-direct" && b.RuleSetID != "xdial-connectivity-anyconnect" {
				card.Rules++
			}
		}
		if card.Icon == "" && card.Rules > 0 {
			card.Icon = "office"
		}
		p.ActiveScenarioID = s.ID
		if l := p.ActiveVPNLine(); l != nil {
			card.Account = l.ID
		}
		cards = append(cards, card)
	}
	view["cards"], _ = json.Marshal(cards)
	view["accounts"], _ = json.Marshal(accounts)
	if id != "" {
		conditions, err := libbox.ScenarioConditions(raw, id)
		if err != nil {
			return "", err
		}
		view["conditions"] = json.RawMessage(conditions)
	}
	out, err := json.Marshal(view)
	return string(out), err
}

func editAccount(raw, input string) (string, error) {
	var cmd struct{ ID, Username, Password string }
	var doc map[string]json.RawMessage
	var lines []map[string]json.RawMessage
	if json.Unmarshal([]byte(input), &cmd) != nil || cmd.ID == "" ||
		(strings.TrimSpace(cmd.Username) == "") != (cmd.Password == "") ||
		json.Unmarshal([]byte(raw), &doc) != nil || json.Unmarshal(doc["lines"], &lines) != nil {
		return "", errors.New("invalid account")
	}
	for _, line := range lines {
		var id, kind string
		if json.Unmarshal(line["id"], &id) != nil || id != cmd.ID || json.Unmarshal(line["type"], &kind) != nil || kind != "vpn" {
			continue
		}
		if cmd.Password == "" {
			delete(line, "vpn_username")
			delete(line, "vpn_password")
		} else {
			line["vpn_username"], _ = json.Marshal(cmd.Username)
			line["vpn_password"], _ = json.Marshal(cmd.Password)
		}
		doc["lines"], _ = json.Marshal(lines)
		out, err := json.Marshal(doc)
		return string(out), err
	}
	return "", errors.New("account unavailable")
}
