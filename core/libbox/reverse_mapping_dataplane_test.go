//go:build with_gvisor && !windows

package libbox

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/netip"
	"strconv"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/config"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/sing/service"

	mDNS "github.com/miekg/dns"
)

// TestNEReverseMappingRoutesUnsniffedCNIPToDirect proves that a PlatformNE
// config with dns.reverse_mapping routes literal-IP traffic (such as custom
// QUIC / PCDN UDP where sniffing extracts no SNI) to the matched CN domain's
// Direct outbound even across a CNAME chain with a short DNS TTL.
func TestNEReverseMappingRoutesUnsniffedCNIPToDirect(t *testing.T) {
	echoListener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen echo: %v", err)
	}
	defer echoListener.Close()
	echoAddr := echoListener.Addr().(*net.TCPAddr)
	go func() {
		for {
			conn, acceptErr := echoListener.Accept()
			if acceptErr != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				_, _ = io.Copy(c, c)
			}(conn)
		}
	}()

	// Local fake ISP DNS answering a CNAME chain with a short 10s TTL.
	dnsPacketConn, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen fake dns: %v", err)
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
					&mDNS.CNAME{
						Hdr:    mDNS.RR_Header{Name: r.Question[0].Name, Rrtype: mDNS.TypeCNAME, Class: mDNS.ClassINET, Ttl: 10},
						Target: "edge.wsglb0.com.",
					},
					&mDNS.A{
						Hdr: mDNS.RR_Header{Name: "edge.wsglb0.com.", Rrtype: mDNS.TypeA, Class: mDNS.ClassINET, Ttl: 10},
						A:   net.IPv4(127, 0, 0, 1),
					},
				}
			}
			_ = w.WriteMsg(resp)
		}),
	}
	go func() { _ = dnsServer.ActivateAndServe() }()
	defer func() { _ = dnsServer.Shutdown() }()

	profile := &config.Profile{
		ID: "cn-reverse-map",
		Lines: []config.Line{
			{ID: "direct", Name: "直连", Type: config.LineTypeDirect, Enabled: true},
			// Unreachable proxy as default so falling through to route.final fails immediately.
			{
				ID:             "overseas",
				Name:           "海外",
				Type:           config.LineTypeTrojan,
				Enabled:        true,
				TrojanServer:   "127.0.0.1",
				TrojanPort:     1,
				TrojanPassword: "test",
				TrojanSNI:      "overseas.example",
			},
		},
		RuleSets: []config.RuleSet{
			{
				ID:      "cn-domains",
				Name:    "CN 域名",
				Type:    config.RuleSetTypeManual,
				Enabled: true,
				Domains: []string{"douyincdn.com"},
			},
		},
		Scenarios: []config.Scenario{{
			ID:            "cn",
			Name:          "在国内",
			Bindings:      []config.RuleBinding{{RuleSetID: "cn-domains", LineID: "direct"}},
			DefaultLineID: "overseas",
		}},
		ActiveScenarioID: "cn",
	}

	rawConfig, err := config.GenerateSingBoxAndroid(profile, t.TempDir(), []string{"127.0.0.1"})
	if err != nil {
		t.Fatalf("GenerateSingBoxAndroid: %v", err)
	}

	// Point xdial-public-dns at our ephemeral local test DNS port and omit TUN
	// inbound so we can drive the real Router + DNSRouter in-process.
	var cfg map[string]any
	if err := json.Unmarshal(rawConfig, &cfg); err != nil {
		t.Fatalf("unmarshal generated config: %v", err)
	}
	dnsMap := cfg["dns"].(map[string]any)
	for _, item := range dnsMap["servers"].([]any) {
		server := item.(map[string]any)
		if server["tag"] == config.MobilePublicDNSTag {
			server["server_port"] = dnsPort
		}
	}
	cfg["inbounds"] = []any{}
	patchedJSON, err := json.Marshal(cfg)
	if err != nil {
		t.Fatalf("marshal test config: %v", err)
	}

	ctx := boxContext(context.Background())
	var options option.Options
	if err := options.UnmarshalJSONContext(ctx, patchedJSON); err != nil {
		t.Fatalf("decode sing-box options: %v", err)
	}
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		t.Fatalf("box.New: %v", err)
	}
	if err := instance.Start(); err != nil {
		t.Fatalf("box.Start: %v", err)
	}
	defer instance.Close()

	dnsRouter := service.FromContext[adapter.DNSRouter](ctx)
	if dnsRouter == nil {
		t.Fatal("DNSRouter unavailable in sing-box context")
	}

	// Step 1: Resolve pull-flv.douyincdn.com through sing-box's DNS router.
	query := new(mDNS.Msg)
	query.SetQuestion("pull-flv.douyincdn.com.", mDNS.TypeA)
	dnsResp, err := dnsRouter.Exchange(ctx, query, adapter.DNSQueryOptions{})
	if err != nil {
		t.Fatalf("DNSRouter.Exchange: %v", err)
	}
	if len(dnsResp.Answer) < 2 {
		t.Fatalf("expected CNAME+A DNS response, got %v", dnsResp.Answer)
	}
	gotDomain, ok := dnsRouter.LookupReverseMapping(netip.MustParseAddr("127.0.0.1"))
	if !ok || gotDomain != "pull-flv.douyincdn.com" {
		t.Fatalf("LookupReverseMapping(127.0.0.1) = (%q, %v), want (pull-flv.douyincdn.com, true)", gotDomain, ok)
	}

	// Step 2: Open a raw literal-IP connection (no TLS/HTTP/QUIC SNI) to 127.0.0.1:<echoPort>.
	// Because reverse_mapping restores pull-flv.douyincdn.com before rule matching,
	// it must route to Direct (our local echo server) instead of the broken default proxy.
	clientConn, serverSide := net.Pipe()
	defer clientConn.Close()

	router := service.FromContext[adapter.Router](ctx)
	if router == nil {
		router = instance.Router()
	}
	metadata := adapter.InboundContext{
		Inbound:     "tun-in",
		InboundType: "tun",
		Network:     "tcp",
		Source:      M.ParseSocksaddr("198.18.0.1:40000"),
		Destination: M.ParseSocksaddr(net.JoinHostPort("127.0.0.1", strconv.Itoa(echoAddr.Port))),
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		router.RouteConnectionEx(ctx, serverSide, metadata, nil)
	}()

	_ = clientConn.SetDeadline(time.Now().Add(3 * time.Second))
	payload := []byte("unsniffable-binary-stream")
	if _, err := clientConn.Write(payload); err != nil {
		t.Fatalf("write payload: %v", err)
	}
	reply := make([]byte, len(payload))
	if _, err := io.ReadFull(clientConn, reply); err != nil {
		t.Fatalf("read echoed payload (connection likely fell through to non-direct default): %v", err)
	}
	if string(reply) != string(payload) {
		t.Fatalf("echo reply = %q, want %q", string(reply), string(payload))
	}
	_ = clientConn.Close()
	<-done
}
