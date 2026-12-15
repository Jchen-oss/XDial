//go:build harmony && arm64

package main

import (
	"encoding/json"
	"errors"
	"os"
	"strings"
	"syscall"
	"testing"

	"github.com/kafeifei/xdial/core/libbox"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

func TestTunnelMTU(t *testing.T) {
	const source = `{"inbounds":[{"type":"tun","mtu":4064,"stack":"gvisor"},{"type":"socks","listen_port":1234}],"route":{"value":9007199254740993}}`
	got, err := tunnelMTU(source, 1500)
	if err != nil {
		t.Fatal(err)
	}
	var root map[string]json.RawMessage
	if err = json.Unmarshal([]byte(got), &root); err != nil {
		t.Fatal(err)
	}
	if string(root["route"]) != `{"value":9007199254740993}` || string(root["inbounds"]) != `[{"mtu":1500,"stack":"gvisor","type":"tun"},{"listen_port":1234,"type":"socks"}]` {
		t.Fatal(got)
	}
	for _, invalid := range []string{`{}`, `{"inbounds":[{"type":"socks"}]}`, `{"inbounds":[{"type":"tun"},{"type":"tun"}]}`} {
		if _, err := tunnelMTU(invalid, 1500); err == nil {
			t.Fatalf("accepted %s", invalid)
		}
	}
}

func TestSystemTunnelDoesNotConsumeBorrowedFD(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	for _, fd := range []int{-1, int(r.Fd())} {
		options := tun.Options{MTU: 1500}
		dev, err := systemTunnel(fd)(&options, option.TunPlatformOptions{})
		if err == nil || dev != nil {
			t.Fatal("unexpected TUN")
		}
		if options.FileDescriptor != 0 {
			if _, err = unix.FcntlInt(uintptr(options.FileDescriptor), unix.F_GETFD, 0); !errors.Is(err, syscall.EBADF) {
				t.Fatal("duplicate leaked")
			}
		}
	}
	if _, err = r.Stat(); err != nil {
		t.Fatal(err)
	}
}

const dualProfile = `{
 "lines":[{"id":"direct","type":"direct","enabled":true},
 {"id":"ss","type":"shadowsocks","enabled":true,"ss_server":"192.0.2.7","ss_port":18085,"ss_password":"fixture","ss_method":"aes-128-gcm"}],
 "rule_sets":[{"id":"host","type":"manual","enabled":true,"domains":["example.net"]},{"id":"ip","type":"manual","enabled":true,"cidrs":["192.0.2.6/32"]}],
 "scenarios":[{"id":"split","default_line_id":"direct","bindings":[{"rule_set_id":"host","line_id":"ss"},{"rule_set_id":"ip","line_id":"ss"}]},
 {"id":"plain","default_line_id":"direct"}],"active_scenario_id":"split"}`

func TestAcceptanceProfile(t *testing.T) {
	for _, raw := range []string{dualProfile, `{"lines":[{"id":"direct","type":"direct","enabled":true}],"scenarios":[{"id":"d","default_line_id":"direct"}],"active_scenario_id":"d"}`} {
		if err := validateAcceptanceProfile(raw); err != nil {
			t.Fatal(err)
		}
	}
	for _, bad := range [][2]string{{"fixture", ""}, {"18085", "65536"}, {"shadowsocks", "vmess"}, {"manual", "url"}, {`"line_id":"ss"`, `"line_id":"missing"`}, {`"active_scenario_id":"split"`, `"active_scenario_id":"missing"`}} {
		err := validateAcceptanceProfile(strings.Replace(dualProfile, bad[0], bad[1], 1))
		if err == nil || strings.Contains(err.Error(), "fixture") {
			t.Fatalf("bad validation for %q", bad[0])
		}
	}
}

func TestDualEgressCompilation(t *testing.T) {
	for _, active := range []string{"split", "plain"} {
		raw := strings.Replace(dualProfile, `"active_scenario_id":"split"`, `"active_scenario_id":"`+active+`"`, 1)
		core := libbox.New(nil)
		defer core.Stop()
		data, err := core.PrepareAndroidConfig(raw, `["192.0.2.53"]`, t.TempDir(), nil)
		if err != nil {
			t.Fatal(err)
		}
		data, err = tunnelMTU(data, 1500)
		if err != nil {
			t.Fatal(err)
		}
		var doc struct {
			Route struct {
				Final string
				Rules []struct {
					Outbound string
					Domain   []string `json:"domain_suffix"`
					CIDR     []string `json:"ip_cidr"`
				}
			}
			DNS struct {
				Final   string
				Servers []struct{ Type, Tag, Detour, Server string }
				Rules   []struct {
					Server string
					Domain []string `json:"domain_suffix"`
				}
			}
		}
		if err = json.Unmarshal([]byte(data), &doc); err != nil {
			t.Fatal(err)
		}
		direct, proxy, rule, domain, ip := false, false, false, false, false
		for _, s := range doc.DNS.Servers {
			if s.Tag == doc.DNS.Final && s.Type == "udp" && s.Server == "192.0.2.53" {
				direct = true
			}
			if s.Type == "https" && s.Detour == "proxy-ss" {
				proxy = true
				for _, r := range doc.DNS.Rules {
					if r.Server == s.Tag && len(r.Domain) == 1 && r.Domain[0] == "example.net" {
						rule = true
					}
				}
			}
		}
		for _, r := range doc.Route.Rules {
			if r.Outbound != "proxy-ss" {
				continue
			}
			domain = domain || len(r.Domain) == 1 && r.Domain[0] == "example.net"
			ip = ip || len(r.CIDR) == 1 && r.CIDR[0] == "192.0.2.6/32"
		}
		split := active == "split"
		if doc.Route.Final != "direct" || !direct || proxy != split || rule != split || domain != split || ip != split {
			t.Fatalf("%s final=%q DNS direct=%v proxy=%v bound=%v route domain=%v ip=%v", active, doc.Route.Final, direct, proxy, rule, domain, ip)
		}
	}
}
