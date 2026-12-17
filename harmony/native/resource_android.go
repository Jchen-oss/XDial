//go:build harmony && arm64

package main

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"github.com/kafeifei/xdial/core/libbox"
	shadowsocks "github.com/sagernet/sing-shadowsocks2"
)

type resourceEdit struct {
	ID, Type, Name, Server, Port, Username, Password, Method, URL, Format, Domains, CIDRs string
	Creating                                                                              bool
	Enabled                                                                               *bool
}

// Project editable fields only. Never send passwords or opaque native options to the UI.
func resourceDetail(raw, id, collection string) (string, error) {
	var root map[string]json.RawMessage
	var entries []struct {
		ID, Name, Type, URL, Format string
		Enabled                     bool
		VPNServer                   string `json:"vpn_server"`
		Username                    string `json:"vpn_username"`
		Server                      string `json:"ss_server"`
		Port                        int    `json:"ss_port"`
		Method                      string `json:"ss_method"`
		Domains, CIDRs              []string
	}
	if json.Unmarshal([]byte(raw), &root) == nil && json.Unmarshal(root[collection], &entries) == nil {
		for _, v := range entries {
			if v.ID == id {
				if v.Type == "vpn" {
					v.Server = v.VPNServer
				}
				data, err := json.Marshal(resourceEdit{
					Username: v.Username, URL: v.URL, Format: v.Format, Enabled: &v.Enabled,
					ID: id, Name: v.Name, Type: v.Type, Server: v.Server,
					Port: strconv.Itoa(v.Port), Method: v.Method,
					Domains: strings.Join(v.Domains, "\n"), CIDRs: strings.Join(v.CIDRs, "\n"),
				})
				return string(data), err
			}
		}
	}
	return "", errors.New("resource unavailable")
}

func editProfileResource(raw, arg, collection string, deleting bool) (string, error) {
	var edit resourceEdit
	if err := json.Unmarshal([]byte(arg), &edit); err != nil {
		return "", err
	}
	edit.Name = strings.TrimSpace(edit.Name)
	if edit.ID == "" || (!deleting && (edit.Name == "" || len([]rune(edit.Name)) > 80 || strings.ContainsAny(edit.Name, "\x00\r\n"))) {
		return "", errors.New("invalid resource identity")
	}
	if collection == "rule_sets" && (edit.ID == "xdial-connectivity-direct" || edit.ID == "xdial-connectivity-anyconnect") {
		return "", errors.New("built-in connectivity rule")
	}
	var root map[string]json.RawMessage
	if err := json.Unmarshal([]byte(raw), &root); err != nil {
		return "", err
	}
	if root == nil {
		return "", errors.New("invalid profile")
	}
	var entries []json.RawMessage
	if contents, ok := root[collection]; ok {
		if err := json.Unmarshal(contents, &entries); err != nil {
			return "", err
		}
	}
	entry := map[string]json.RawMessage{}
	index := -1
	for i, item := range entries {
		var identity struct{ ID, Type string }
		if err := json.Unmarshal(item, &identity); err != nil {
			return "", err
		}
		if identity.ID != edit.ID {
			continue
		}
		if edit.Creating || identity.Type != edit.Type {
			return "", errors.New("resource identity changed")
		}
		if deleting && identity.Type == "direct" {
			return "", errors.New("built-in direct line")
		}
		index = i
		if err := json.Unmarshal(item, &entry); err != nil {
			return "", err
		}
		break
	}
	if index == -1 && !edit.Creating {
		return "", errors.New("resource unavailable")
	}
	if deleting {
		if index < 0 {
			return "", errors.New("resource unavailable")
		}
		entries = slices.Delete(entries, index, index+1)
	} else {
		// A blank password preserves the existing secret without returning it to the form.
		if !edit.Creating && edit.Type == "shadowsocks" && edit.Password == "" {
			if err := json.Unmarshal(entry["ss_password"], &edit.Password); err != nil {
				return "", err
			}
		}
		if !edit.Creating && edit.Type == "vpn" && edit.Password == "" {
			var oldUser, oldServer string
			_ = json.Unmarshal(entry["vpn_username"], &oldUser)
			_ = json.Unmarshal(entry["vpn_server"], &oldServer)
			if oldUser == edit.Username && oldServer == edit.Server {
				_ = json.Unmarshal(entry["vpn_password"], &edit.Password)
			} else if oldUser != "" {
				return "", errors.New("re-enter credentials for new endpoint")
			}
		}
		fields, err := edit.fields(collection)
		if err != nil {
			return "", err
		}
		fields["name"] = edit.Name
		if edit.Creating {
			fields["id"], fields["type"], fields["enabled"] = edit.ID, edit.Type, true
		}

		if edit.Enabled != nil {
			fields["enabled"] = *edit.Enabled
		}
		for key, value := range fields {
			encoded, err := json.Marshal(value)
			if err != nil {
				return "", err
			}
			entry[key] = encoded
		}
		item, err := json.Marshal(entry)
		if err != nil {
			return "", err
		}
		if edit.Creating && collection == "rule_sets" {
			entries = slices.Insert(entries, 0, json.RawMessage(item))
		} else if edit.Creating {
			entries = append(entries, item)
		} else {
			entries[index] = item
		}
	}
	contents, err := json.Marshal(entries)
	if err != nil {
		return "", err
	}
	root[collection] = contents
	encoded, err := json.Marshal(root)
	if err != nil {
		return "", err
	}
	return string(encoded), libbox.ValidateProfileDocument(string(encoded))
}

func (edit resourceEdit) fields(collection string) (map[string]any, error) {
	switch collection {
	case "lines":
		switch edit.Type {
		case "vpn":
			server := strings.TrimSpace(edit.Server)
			address := server
			if !strings.Contains(address, "://") {
				address = "https://" + address
			}
			endpoint, err := url.Parse(address)
			if err != nil || endpoint.Scheme != "https" || endpoint.Hostname() == "" || endpoint.User != nil || endpoint.Fragment != "" {
				return nil, errors.New("invalid AnyConnect server")
			}
			if port := endpoint.Port(); port != "" {
				number, err := strconv.Atoi(port)
				if err != nil || number < 1 || number > 65535 {
					return nil, errors.New("invalid AnyConnect port")
				}
			}
			username := strings.TrimSpace(edit.Username)
			if (username == "") != (edit.Password == "") ||
				(edit.Enabled != nil && *edit.Enabled && username == "") {
				return nil, errors.New("incomplete AnyConnect credentials")
			}
			return map[string]any{"vpn_server": server, "vpn_username": username, "vpn_password": edit.Password}, nil
		case "shadowsocks":
			server := strings.TrimSpace(edit.Server)
			port, err := strconv.Atoi(strings.TrimSpace(edit.Port))
			method := strings.TrimSpace(edit.Method)
			if server == "" || strings.ContainsAny(server, "/?#@") || strings.IndexFunc(server, unicode.IsSpace) >= 0 ||
				err != nil || port < 1 || port > 65535 || method == "" || edit.Password == "" {
				return nil, errors.New("invalid Shadowsocks configuration")
			}
			if strings.Contains(server, ":") && net.ParseIP(strings.Trim(server, "[]")) == nil {
				return nil, errors.New("Shadowsocks server must not include a port")
			}
			if _, err := shadowsocks.CreateMethod(context.Background(), method, shadowsocks.MethodOptions{Password: edit.Password}); err != nil {
				return nil, errors.New("invalid Shadowsocks encryption method or password")
			}
			return map[string]any{"ss_server": strings.Trim(server, "[]"), "ss_port": port, "ss_method": method, "ss_password": edit.Password}, nil
		case "direct":
			return nil, errors.New("built-in direct line")
		}
	case "rule_sets":
		switch edit.Type {
		case "manual":
			domains, cidrs := resourceList(edit.Domains), resourceList(edit.CIDRs)
			if len(domains)+len(cidrs) == 0 {
				return nil, errors.New("missing matching conditions")
			}
			for _, domain := range domains {
				if strings.ContainsAny(domain, "/?#@:*") || strings.Trim(domain, ".") == "" {
					return nil, errors.New("invalid domain suffix")
				}
			}
			for _, cidr := range cidrs {
				if _, _, err := net.ParseCIDR(cidr); err != nil {
					return nil, errors.New("invalid CIDR")
				}
			}
			return map[string]any{"domains": domains, "cidrs": cidrs}, nil
		case "url":
			source := strings.TrimSpace(edit.URL)
			if err := libbox.ValidateProfileSourceURL(source); err != nil {
				return nil, err
			}
			format := edit.Format
			if format == "" {
				format = "auto"
			}
			switch format {
			case "auto", "srs", "json", "text", "source", "binary":
				return map[string]any{"url": source, "format": format}, nil
			default:
				return nil, errors.New("unsupported rule set format")
			}
		}
	}
	return nil, errors.New("unsupported resource")
}

func resourceList(value string) []string {
	return strings.FieldsFunc(value, func(char rune) bool {
		return unicode.IsSpace(char) || char == ',' || char == '，'
	})
}
