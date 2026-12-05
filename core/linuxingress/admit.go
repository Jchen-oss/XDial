//go:build linux && !android

package linuxingress

import (
	"errors"
	"strings"
)

// Admit decides whether a hosts declaration can be connected. It does not read
// or write /etc/nsswitch.conf. nscd is always refused: a shared cache can
// answer without presenting the original caller. The resolve module is
// admitted only when the caller has a kernel-authenticated front that
// applications will actually use. frontReady must not be inferred from a
// private test socket.
func Admit(hosts string, frontReady, nscdPresent bool) error {
	if len(hosts) > 16384 {
		return errors.New("NSS declaration exceeds bound")
	}
	if err := validateHosts(hosts, frontReady); err != nil {
		return err
	}
	if nscdPresent {
		return errors.New("shared NSS cache requires a caller-aware ingress")
	}
	return nil
}

func validateHosts(text string, frontReady bool) error {
	found := false
	for _, line := range strings.Split(text, "\n") {
		line = strings.SplitN(line, "#", 2)[0]
		parts := strings.SplitN(line, ":", 2)
		if len(parts) != 2 || strings.TrimSpace(parts[0]) != "hosts" {
			continue
		}
		if found {
			return errors.New("ambiguous NSS hosts declaration")
		}
		found = true
		modules, err := hostModules(parts[1])
		if err != nil {
			return err
		}
		dns := false
		resolve := false
		for _, name := range modules {
			if !moduleAllowed(name, frontReady) {
				return errors.New("NSS module requires a caller-aware ingress")
			}
			dns = dns || name == "dns"
			resolve = resolve || name == "resolve"
		}
		if !dns && !(frontReady && resolve) {
			return errors.New("no application DNS socket ingress")
		}
	}
	if !found {
		return errors.New("missing NSS hosts declaration")
	}
	return nil
}

func hostModules(value string) ([]string, error) {
	var b strings.Builder
	action := false
	for _, r := range value {
		switch {
		case r == '[':
			if action {
				return nil, errors.New("invalid NSS action")
			}
			action = true
			b.WriteByte(' ')
		case r == ']':
			if !action {
				return nil, errors.New("invalid NSS action")
			}
			action = false
			b.WriteByte(' ')
		default:
			if !action {
				b.WriteRune(r)
			}
		}
	}
	if action {
		return nil, errors.New("unterminated NSS action")
	}
	return strings.Fields(b.String()), nil
}

func moduleAllowed(name string, frontReady bool) bool {
	switch name {
	case "files", "dns", "myhostname", "mymachines", "mdns", "mdns4", "mdns6", "mdns_minimal", "mdns4_minimal", "mdns6_minimal":
		return true
	case "resolve":
		return frontReady
	default:
		return false
	}
}
