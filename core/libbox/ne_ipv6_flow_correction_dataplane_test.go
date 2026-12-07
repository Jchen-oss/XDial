//go:build with_gvisor && !windows

package libbox

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"io"
	"net"
	"net/netip"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/config"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"

	mDNS "github.com/miekg/dns"
)

// TestNEIPv6FlowToVPNLineIsCorrectedToIPv4AndSucceeds verifies end-to-end that
// on PlatformNE, when a client opens a TLS flow to a public IPv6 address (for
// example via HTTPDNS or a pre-tunnel 5G cache) whose sniffed SNI routes to the
// IPv4-only AnyConnect line (either via an explicit VPN binding or default VPN
// route), sing-box resolves that domain IPv4-only through xdial-anyconnect-dns
// and connects over IPv4 instead of hitting vpnOutbound's IPv6 hard-rejection.
func TestNEIPv6FlowToVPNLineIsCorrectedToIPv4AndSucceeds(t *testing.T) {
	const targetDomain = "api.merchant.example"
	tlsServer := startFlowCorrectionTLSServer(t, targetDomain)

	// Fake enterprise DNS returning only IPv4 (127.0.0.1) for targetDomain and
	// simulating what AnyConnect's xdial-anyconnect-dns answers on A queries.
	dnsPacketConn, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen fake enterprise dns: %v", err)
	}
	defer dnsPacketConn.Close()
	dnsPort := dnsPacketConn.LocalAddr().(*net.UDPAddr).Port

	dnsServer := &mDNS.Server{
		PacketConn: dnsPacketConn,
		Handler: mDNS.HandlerFunc(func(w mDNS.ResponseWriter, r *mDNS.Msg) {
			resp := new(mDNS.Msg)
			resp.SetReply(r)
			if len(r.Question) == 1 && r.Question[0].Qtype == mDNS.TypeA {
				resp.Answer = []mDNS.RR{
					&mDNS.A{
						Hdr: mDNS.RR_Header{
							Name:   r.Question[0].Name,
							Rrtype: mDNS.TypeA,
							Class:  mDNS.ClassINET,
							Ttl:    60,
						},
						A: net.IPv4(127, 0, 0, 1),
					},
				}
			}
			_ = w.WriteMsg(resp)
		}),
	}
	go func() { _ = dnsServer.ActivateAndServe() }()
	defer func() { _ = dnsServer.Shutdown() }()

	// Domestic-shaped profile: cn-domains -> direct, default -> vpn (IPv4-only).
	profile := &config.Profile{
		ID: "ne-ipv6-correction",
		Lines: []config.Line{
			{ID: "direct", Name: "直连", Type: config.LineTypeDirect, Enabled: true},
			{ID: "corp-vpn", Name: "公司 VPN", Type: config.LineTypeVPN, Enabled: true, VPNServer: "vpn.example.com:443", VPNUsername: "u"},
		},
		RuleSets: []config.RuleSet{
			{
				ID:      "cn-domains",
				Name:    "中国域名",
				Type:    config.RuleSetTypeManual,
				Enabled: true,
				Domains: []string{"weixin.qq.com"},
			},
		},
		Scenarios: []config.Scenario{{
			ID:            "domestic",
			Name:          "在国内",
			Bindings:      []config.RuleBinding{{RuleSetID: "cn-domains", LineID: "direct"}},
			DefaultLineID: "corp-vpn",
		}},
		ActiveScenarioID: "domestic",
	}

	rawConfig, err := config.GenerateSingBoxFor(profile, 0, "", config.PlatformNE, t.TempDir())
	if err != nil {
		t.Fatalf("GenerateSingBoxFor(PlatformNE): %v", err)
	}

	// Replace xdial-anyconnect DNS with our local UDP server and replace vpn
	// outbound with an IPv4-only direct/loopback-capable test outbound or keep
	// the generated route rules untouched so we test the real PlatformNE route
	// table produced by core/config!
	var cfg map[string]any
	if err := json.Unmarshal(rawConfig, &cfg); err != nil {
		t.Fatalf("unmarshal generated NE config: %v", err)
	}
	// Replace xdial-anyconnect transport with a UDP transport pointing at our
	// local fake enterprise DNS while keeping the exact tag xdial-anyconnect-dns.
	dnsMap := cfg["dns"].(map[string]any)
	for _, rawServer := range dnsMap["servers"].([]any) {
		server := rawServer.(map[string]any)
		if server["tag"] == config.TransparentEnterpriseDNSTag {
			server["type"] = "udp"
			server["server"] = "127.0.0.1"
			server["server_port"] = dnsPort
		}
	}
	// Replace vpn outbound with direct (local echo TLS listener is on 127.0.0.1)
	// AND verify that the exact generated route table rewrites the IPv6
	// destination [2409:8a00::1]:port to 127.0.0.1:port! (If it were NOT
	// rewritten, dialing [2409:8a00::1] would fail to reach 127.0.0.1!)
	for _, rawOut := range cfg["outbounds"].([]any) {
		out := rawOut.(map[string]any)
		if out["tag"] == "vpn" {
			out["type"] = "direct"
		}
	}
	cfg["inbounds"] = []any{}
	patchedJSON, err := json.Marshal(cfg)
	if err != nil {
		t.Fatalf("marshal patched config: %v", err)
	}

	ctx := boxContext(context.Background())
	var options option.Options
	if err := options.UnmarshalJSONContext(ctx, patchedJSON); err != nil {
		t.Fatalf("unmarshal sing-box options: %v", err)
	}
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		t.Fatalf("box.New: %v", err)
	}
	if err := instance.Start(); err != nil {
		t.Fatalf("box.Start: %v", err)
	}
	defer instance.Close()

	// Drive a real TLS connection whose destination is a public IPv6 address
	// (simulating a 5G HTTPDNS / pre-tunnel IPv6 answer) into the generated
	// PlatformNE Router.
	clientConn, routerConn := net.Pipe()
	defer clientConn.Close()

	done := make(chan struct{})
	go func() {
		defer close(done)
		instance.Router().RouteConnectionEx(
			ctx,
			routerConn,
			adapter.InboundContext{
				Inbound:     "tun-in",
				InboundType: "tun",
				Source:      M.SocksaddrFrom(netip.MustParseAddr("fd00::1"), 54321),
				Destination: M.SocksaddrFrom(netip.MustParseAddr("2409:8a00::1"), tlsServer.port),
			},
			nil,
		)
	}()

	_ = clientConn.SetDeadline(time.Now().Add(5 * time.Second))
	tlsClient := tls.Client(clientConn, &tls.Config{
		ServerName: targetDomain,
		RootCAs:    tlsServer.roots,
	})
	if err := tlsClient.Handshake(); err != nil {
		t.Fatalf("IPv6-to-VPN flow was not corrected to IPv4: %v", err)
	}
	reply, err := io.ReadAll(tlsClient)
	if err != nil {
		t.Fatalf("read TLS reply: %v", err)
	}
	if string(reply) != "line-endpoint" {
		t.Fatalf("unexpected TLS reply %q, want %q", string(reply), "line-endpoint")
	}
	_ = tlsClient.Close()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("router did not exit after connection closed")
	}
}
