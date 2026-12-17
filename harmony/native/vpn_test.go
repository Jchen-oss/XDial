//go:build harmony && arm64

package main

import (
	"encoding/json"
	"errors"
	"os"
	"slices"
	"strings"
	"syscall"
	"testing"

	"github.com/kafeifei/xdial/core/config"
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

func TestProfile(t *testing.T) {
	for _, raw := range []string{dualProfile, `{"lines":[{"id":"direct","type":"direct","enabled":true}],"scenarios":[{"id":"d","default_line_id":"direct"}],"active_scenario_id":"d"}`} {
		if err := validateProfile(raw); err != nil {
			t.Fatal(err)
		}
	}
	for _, bad := range [][2]string{{"fixture", ""}, {"18085", "65536"}, {"shadowsocks", "vmess"}, {"manual", "url"}, {`"line_id":"ss"`, `"line_id":"missing"`}, {`"active_scenario_id":"split"`, `"active_scenario_id":"missing"`}} {
		err := validateProfile(strings.Replace(dualProfile, bad[0], bad[1], 1))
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

func testLink(id underlay) snapshot {
	s := snapshot{NetID: id, Name: "test", Index: 7, DNS: []string{"192.0.2.53"}}
	s.Facts.Addresses = []string{"192.0.2.1/24"}
	s.Facts.MTU = 1500
	return s
}

func TestRecoverySwitchAndLoss(t *testing.T) {
	wifi, cell := testLink(1), testLink(2)
	r := newRun(preparation{}, session{compiled: "initial"}, wifi)
	var starts []underlay
	stops := 0
	apply := func(s snapshot) {
		t.Helper()
		err := r.reconcile(s, func() int64 { return 100 }, func() error { stops++; return nil }, func(p preparation, ready session) error {
			if (len(starts) == 0) != (ready.compiled == "initial") || p.NetID != s.NetID || p.DNS[0] != s.DNS[0] {
				t.Fatal("stale preparation")
			}
			starts = append(starts, p.NetID)
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	apply(wifi)
	wifi.Validated = true
	apply(wifi)
	apply(cell)
	apply(snapshot{})
	apply(snapshot{})
	if !strings.Contains(r.intent.Snapshot(), "waiting_network") {
		t.Fatal(r.intent.Snapshot())
	}
	apply(wifi)
	wifi.DNS = []string{"192.0.2.54"}
	apply(wifi)
	if !slices.Equal(starts, []underlay{1, 2, 1, 1}) || stops != 4 {
		t.Fatalf("starts=%v stops=%d", starts, stops)
	}
}

func TestRecoveryBackoffAndManualStop(t *testing.T) {
	for _, cancel := range []bool{true, false} {
		link := testLink(1)
		r := newRun(preparation{}, session{}, link)
		var now int64
		attempts := 0
		drive := func() {
			t.Helper()
			err := r.reconcile(link, func() int64 { return now }, func() error { return nil }, func(preparation, session) error {
				attempts++
				if attempts == 1 {
					return syscall.ENETUNREACH
				}
				return nil
			})
			if err != nil {
				t.Fatal(err)
			}
		}
		drive()
		delay := r.intent.RetryAfter(now)
		if delay <= 0 {
			t.Fatal("missing retry")
		}
		now += delay - 1
		drive()
		if attempts != 1 {
			t.Fatal("early retry")
		}
		now++
		if cancel {
			r.intent.RequestConnection(false)
			drive()
			link = testLink(2)
			drive()
			if attempts != 1 || r.intent.RetryAfter(now) != -1 {
				t.Fatal("late callback restarted VPN")
			}
		} else {
			drive()
			if attempts != 2 || !strings.Contains(r.intent.Snapshot(), "connected") {
				t.Fatal(r.intent.Snapshot())
			}
		}
	}
}

func TestRecoveryRejectsStaleHandoffAndTerminalError(t *testing.T) {
	r := newRun(preparation{}, session{compiled: "obsolete"}, testLink(1))
	err := r.reconcile(testLink(2), monotonicMS, func() error { return nil }, func(_ preparation, s session) error {
		if s.compiled != "" {
			t.Fatal("reused configuration after TUN handoff race")
		}
		return syscall.EACCES
	})
	if err == nil || !strings.Contains(r.intent.Snapshot(), "failed") {
		t.Fatal(r.intent.Snapshot())
	}
}

type scenarioEngine struct {
	fail  string
	calls []string
}

func (e *scenarioEngine) step(name string) error {
	e.calls = append(e.calls, name)
	if e.fail == name {
		return errors.New("injected failure")
	}
	return nil
}
func (e *scenarioEngine) PrepareHarmonySwitch(raw, dns, base, interfaces, name string, index int, mtu uint32) error {
	if scenarioSummary(raw).Selected != 2 || mtu != 1500 || name != "test" || index != 7 || dns != `["192.0.2.53"]` {
		return errors.New("wrong candidate")
	}
	return e.step("prepare")
}
func (e *scenarioEngine) AndroidPreparedSwitchReady(string) (bool, error) {
	return e.fail != "ready", e.step("ready")
}
func (e *scenarioEngine) AbortPreparedSwitch() error   { return e.step("abort") }
func (e *scenarioEngine) CommitPreparedSwitch() error  { return e.step("commit") }
func (e *scenarioEngine) RetireCommittedSwitch() error { return e.step("retire") }

func TestScenarioTransactionAndNetworkRecovery(t *testing.T) {
	for _, fail := range []string{"prepare", "ready", "commit", "retire", ""} {
		t.Run("failure-"+fail, func(t *testing.T) {
			link := testLink(1)
			r := newRun(preparation{Profile: dualProfile, MTU: 1500}, session{}, link)
			engine := &scenarioEngine{fail: fail}
			if r.selectScenario(engine, testLink(2), 2) == nil || r.selectScenario(engine, link, 3) == nil || len(engine.calls) != 0 {
				t.Fatal("invalid command reached engine")
			}
			err := r.selectScenario(engine, link, 2)
			committed := fail == "" || fail == "retire"
			if committed != (err == nil) || slices.Contains(engine.calls, "abort") != (fail == "ready" || fail == "commit") {
				t.Fatal(engine.calls, err)
			}
			want := 1
			if committed {
				want = 2
			}
			before := len(engine.calls)
			if err = r.selectScenario(engine, link, want); err != nil || len(engine.calls) != before {
				t.Fatal("duplicate commit")
			}
			var restored int
			err = r.reconcile(testLink(2), monotonicMS, func() error { return nil }, func(p preparation, _ session) error {
				restored = scenarioSummary(p.Profile).Selected
				return nil
			})
			if err != nil || restored != want {
				t.Fatalf("recovered %d want %d: %v", restored, want, err)
			}
		})
	}
}

func TestNetworkReconnectPreference(t *testing.T) {
	link := testLink(1)
	r := newRun(preparation{StopOnNetworkChange: true}, session{}, link)
	starts, stops := 0, 0
	apply := func(s snapshot) error {
		return r.reconcile(s, func() int64 { return 0 }, func() error { stops++; return nil },
			func(preparation, session) error { starts++; return nil })
	}
	if apply(link) != nil || apply(link) != nil || apply(testLink(2)) == nil || starts != 1 || stops != 1 {
		t.Fatalf("unexpected network policy: %d starts %d stops", starts, stops)
	}
}

func TestAccountDocumentDoesNotEnableEnterpriseRuntime(t *testing.T) {
	const raw = `{"lines":[{"id":"vpn","name":"Office","type":"vpn","enabled":true,"vpn_server":"vpn.example.org"}],"scenarios":[{"id":"s","default_line_id":"vpn"}],"active_scenario_id":"s"}`
	if validateDocument(raw) != nil || validateProfile(raw) == nil {
		t.Fatal("unexpected enterprise availability")
	}
}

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
