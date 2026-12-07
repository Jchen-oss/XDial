package libbox

import (
	"context"
	stdjson "encoding/json"
	"errors"
	"net"
	"net/netip"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	boxDNS "github.com/sagernet/sing-box/dns"
	M "github.com/sagernet/sing/common/metadata"

	mDNS "github.com/miekg/dns"
)

func TestInterfaceAddressFamilyCapability(t *testing.T) {
	tests := []struct {
		name         string
		prefixes     []string
		wantIPv4     bool
		wantGlobalV6 bool
		wantULAV6    bool
	}{
		{
			name:         "empty fails open",
			prefixes:     nil,
			wantIPv4:     false,
			wantGlobalV6: false,
			wantULAV6:    false,
		},
		{
			name:         "ipv4 only wifi",
			prefixes:     []string{"192.168.1.25/24"},
			wantIPv4:     true,
			wantGlobalV6: false,
			wantULAV6:    false,
		},
		{
			name:         "ipv4 with link-local and ULA ipv6",
			prefixes:     []string{"192.168.1.25/24", "fe80::1/64", "fd12:3456:789a::1/64"},
			wantIPv4:     true,
			wantGlobalV6: false,
			wantULAV6:    true,
		},
		{
			name:         "dual-stack 5G cellular",
			prefixes:     []string{"10.20.30.40/32", "fe80::1/64", "2409:8900:1234::1/64"},
			wantIPv4:     true,
			wantGlobalV6: true,
			wantULAV6:    false,
		},
		{
			name:         "ipv6-only cellular",
			prefixes:     []string{"fe80::1/64", "2409:8900:1234::1/64"},
			wantIPv4:     false,
			wantGlobalV6: true,
			wantULAV6:    false,
		},
		{
			name:         "loopback and link-local ipv4 ignored",
			prefixes:     []string{"127.0.0.1/8", "169.254.1.2/16", "::1/128"},
			wantIPv4:     false,
			wantGlobalV6: false,
			wantULAV6:    false,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			var prefixes []netip.Prefix
			for _, raw := range tc.prefixes {
				prefixes = append(prefixes, netip.MustParsePrefix(raw))
			}
			gotV4, gotV6, gotULA := interfaceAddressFamilyCapability(prefixes)
			if gotV4 != tc.wantIPv4 || gotV6 != tc.wantGlobalV6 || gotULA != tc.wantULAV6 {
				t.Fatalf("interfaceAddressFamilyCapability(%v) = (%v, %v, %v), want (%v, %v, %v)",
					tc.prefixes, gotV4, gotV6, gotULA, tc.wantIPv4, tc.wantGlobalV6, tc.wantULAV6)
			}
		})
	}
}

func TestMobileUnderlayDNSSuppressesAAAAOnlyWithoutGlobalIPv6(t *testing.T) {
	cases := []struct {
		name           string
		addresses      []netip.Prefix
		qtype          uint16
		lookupAddrs    []netip.Addr
		wantCalled     bool
		wantAnswers    int
		wantSuppressed uint64
	}{
		{
			name:           "ipv4 only wifi short-circuits AAAA",
			addresses:      []netip.Prefix{netip.MustParsePrefix("192.168.1.5/24"), netip.MustParsePrefix("fe80::1/64")},
			qtype:          mDNS.TypeAAAA,
			lookupAddrs:    []netip.Addr{netip.MustParseAddr("2409:8a00::1")},
			wantCalled:     false,
			wantAnswers:    0,
			wantSuppressed: 1,
		},
		{
			name:           "ipv4+ULA wifi filters unreachable global AAAA to NODATA",
			addresses:      []netip.Prefix{netip.MustParsePrefix("192.168.1.5/24"), netip.MustParsePrefix("fd00:1234::5/64")},
			qtype:          mDNS.TypeAAAA,
			lookupAddrs:    []netip.Addr{netip.MustParseAddr("2409:8a00::1")},
			wantCalled:     true,
			wantAnswers:    0,
			wantSuppressed: 1,
		},
		{
			name:           "ipv4+ULA wifi preserves reachable ULA AAAA",
			addresses:      []netip.Prefix{netip.MustParsePrefix("192.168.1.5/24"), netip.MustParsePrefix("fd00:1234::5/64")},
			qtype:          mDNS.TypeAAAA,
			lookupAddrs:    []netip.Addr{netip.MustParseAddr("fd00:1234::99")},
			wantCalled:     true,
			wantAnswers:    1,
			wantSuppressed: 0,
		},
		{
			name:           "ipv4+ULA wifi keeps ULA and drops global AAAA in mixed response",
			addresses:      []netip.Prefix{netip.MustParsePrefix("192.168.1.5/24"), netip.MustParsePrefix("fd00:1234::5/64")},
			qtype:          mDNS.TypeAAAA,
			lookupAddrs:    []netip.Addr{netip.MustParseAddr("fd00:1234::99"), netip.MustParseAddr("2409:8a00::1")},
			wantCalled:     true,
			wantAnswers:    1,
			wantSuppressed: 1,
		},
		{
			name:           "ipv4+ULA wifi keeps A",
			addresses:      []netip.Prefix{netip.MustParsePrefix("192.168.1.5/24"), netip.MustParsePrefix("fd00:1234::5/64")},
			qtype:          mDNS.TypeA,
			lookupAddrs:    []netip.Addr{netip.MustParseAddr("198.51.100.1")},
			wantCalled:     true,
			wantAnswers:    1,
			wantSuppressed: 0,
		},
		{
			name:           "dual-stack 5G keeps AAAA",
			addresses:      []netip.Prefix{netip.MustParsePrefix("10.1.2.3/32"), netip.MustParsePrefix("2409:8900::1/64")},
			qtype:          mDNS.TypeAAAA,
			lookupAddrs:    []netip.Addr{netip.MustParseAddr("2409:8a00::1")},
			wantCalled:     true,
			wantAnswers:    1,
			wantSuppressed: 0,
		},
		{
			name:           "ipv6-only cellular keeps AAAA",
			addresses:      []netip.Prefix{netip.MustParsePrefix("2409:8900::1/64")},
			qtype:          mDNS.TypeAAAA,
			lookupAddrs:    []netip.Addr{netip.MustParseAddr("2409:8a00::1")},
			wantCalled:     true,
			wantAnswers:    1,
			wantSuppressed: 0,
		},
		{
			name:           "unknown empty addresses keeps AAAA",
			addresses:      nil,
			qtype:          mDNS.TypeAAAA,
			lookupAddrs:    []netip.Addr{netip.MustParseAddr("2409:8a00::1")},
			wantCalled:     true,
			wantAnswers:    1,
			wantSuppressed: 0,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			diag := &runtimeDiagnostics{}
			lookupCalled := false
			transport := &mobileUnderlayDNSTransport{
				TransportAdapter:   boxDNS.NewTransportAdapter(typeMobileUnderlayDNS, "xdial-direct-dns", nil),
				diag:               diag,
				interfaceIndex:     func() int { return 7 },
				interfaceAddresses: func() []netip.Prefix { return tc.addresses },
				lookup: func(_ context.Context, _ int, _ mDNS.Question, _ time.Duration) (underlayLookupResult, error) {
					lookupCalled = true
					return underlayLookupResult{addresses: tc.lookupAddrs, ttl: 30}, nil
				},
			}
			req := new(mDNS.Msg).SetQuestion("pay.example.com.", tc.qtype)
			resp, err := transport.Exchange(context.Background(), req)
			if err != nil {
				t.Fatalf("Exchange error: %v", err)
			}
			if resp.Rcode != mDNS.RcodeSuccess {
				t.Fatalf("rcode = %d, want NOERROR", resp.Rcode)
			}
			if lookupCalled != tc.wantCalled {
				t.Fatalf("lookupCalled = %v, want %v", lookupCalled, tc.wantCalled)
			}
			if len(resp.Answer) != tc.wantAnswers {
				t.Fatalf("answer count = %d (%v), want %d", len(resp.Answer), resp.Answer, tc.wantAnswers)
			}
			if got := diag.snapshot().UnderlayDNS.SuppressedAAAA; got != tc.wantSuppressed {
				t.Fatalf("suppressed_aaaa = %d, want %d", got, tc.wantSuppressed)
			}
		})
	}
}

func TestMobileUnderlayDNSDiagnosticsTrackTimeoutsAndErrors(t *testing.T) {
	diag := &runtimeDiagnostics{}
	transport := &mobileUnderlayDNSTransport{
		TransportAdapter: boxDNS.NewTransportAdapter(typeMobileUnderlayDNS, "xdial-direct-dns", nil),
		diag:             diag,
		interfaceIndex:   func() int { return 7 },
		lookup: func(_ context.Context, _ int, question mDNS.Question, _ time.Duration) (underlayLookupResult, error) {
			if question.Qtype == mDNS.TypeA {
				return underlayLookupResult{}, context.DeadlineExceeded
			}
			return underlayLookupResult{}, errors.New("resolver error")
		},
	}
	if _, err := transport.Exchange(context.Background(), new(mDNS.Msg).SetQuestion("a.example.", mDNS.TypeA)); err == nil {
		t.Fatal("expected timeout error")
	}
	if _, err := transport.Exchange(context.Background(), new(mDNS.Msg).SetQuestion("b.example.", mDNS.TypeHTTPS)); err == nil {
		t.Fatal("expected generic error")
	}
	got := diag.snapshot().UnderlayDNS
	if got.Queries != 2 || got.Errors != 2 || got.Timeouts != 1 {
		t.Fatalf("unexpected underlay DNS diagnostics: %+v", got)
	}
}

func TestEnterpriseDNSTimeoutBudgetAndDiagnostics(t *testing.T) {
	if got := mobileDNSQuestionTimeout(mDNS.Question{Name: "a.example.", Qtype: mDNS.TypeA, Qclass: mDNS.ClassINET}); got != mobileDNSQueryTimeout {
		t.Fatalf("TypeA timeout = %v, want %v", got, mobileDNSQueryTimeout)
	}
	if got := mobileDNSQuestionTimeout(mDNS.Question{Name: "a.example.", Qtype: mDNS.TypeAAAA, Qclass: mDNS.ClassINET}); got != mobileDNSQueryTimeout {
		t.Fatalf("TypeAAAA timeout = %v, want %v", got, mobileDNSQueryTimeout)
	}
	if got := mobileDNSQuestionTimeout(mDNS.Question{Name: "a.example.", Qtype: mDNS.TypeHTTPS, Qclass: mDNS.ClassINET}); got != mobileDNSAuxQueryTimeout {
		t.Fatalf("TypeHTTPS timeout = %v, want %v", got, mobileDNSAuxQueryTimeout)
	}

	diag := &runtimeDiagnostics{}
	transport := &anyConnectDNSTransport{
		TransportAdapter: boxDNS.NewTransportAdapter(typeAnyConnectDNS, "xdial-anyconnect-dns", nil),
		diag:             diag,
		exchanger: &stubMobileDNSExchanger{
			exchange: func(_ context.Context, msg *mDNS.Msg) (*mDNS.Msg, error) {
				if msg.Question[0].Qtype == mDNS.TypeHTTPS {
					return nil, errMobileDNSTimeout
				}
				return nil, errMobileDNSFailed
			},
		},
	}
	if _, err := transport.Exchange(context.Background(), new(mDNS.Msg).SetQuestion("corp.example.", mDNS.TypeHTTPS)); !errors.Is(err, errMobileDNSFailed) {
		t.Fatalf("expected errMobileDNSFailed, got %v", err)
	}
	if _, err := transport.Exchange(context.Background(), new(mDNS.Msg).SetQuestion("corp.example.", mDNS.TypeA)); !errors.Is(err, errMobileDNSFailed) {
		t.Fatalf("expected errMobileDNSFailed, got %v", err)
	}
	got := diag.snapshot().EnterpriseDNS
	if got.Queries != 2 || got.Errors != 2 || got.Timeouts != 1 || got.AuxErrors != 1 {
		t.Fatalf("unexpected enterprise DNS diagnostics: %+v", got)
	}
}

func TestVPNOutboundDiagnosticsCountIPv6RejectionsAndDialErrors(t *testing.T) {
	diag := &runtimeDiagnostics{}
	outbound := &vpnOutbound{
		line: &anyConnectLineRuntime{}, // empty slot -> fail-closed errAnyConnectLineUnavailable
		diag: diag,
	}

	if _, err := outbound.DialContext(context.Background(), "tcp", M.SocksaddrFrom(netip.MustParseAddr("2409:8a00::1"), 443)); err == nil {
		t.Fatal("expected IPv6 TCP rejection")
	}
	if _, err := outbound.ListenPacket(context.Background(), M.SocksaddrFrom(netip.MustParseAddr("2409:8a00::1"), 443)); err == nil {
		t.Fatal("expected IPv6 UDP rejection")
	}
	if _, err := outbound.DialContext(context.Background(), "tcp", M.SocksaddrFrom(netip.MustParseAddr("198.51.100.1"), 443)); err == nil {
		t.Fatal("expected IPv4 TCP dial error on unavailable line")
	}
	if _, err := outbound.ListenPacket(context.Background(), M.SocksaddrFrom(netip.MustParseAddr("198.51.100.1"), 443)); err == nil {
		t.Fatal("expected IPv4 UDP dial error on unavailable line")
	}

	got := diag.snapshot().AnyConnectOutbound
	if got.IPv6TCPRejected != 1 || got.IPv6UDPRejected != 1 || got.TCPDialErrors != 1 || got.UDPDialErrors != 1 {
		t.Fatalf("unexpected AnyConnect outbound diagnostics: %+v", got)
	}
}

func TestLibboxDiagnosticsSerializesInterfaceCapabilityAndRuntimeCounters(t *testing.T) {
	lb := New(nil)
	err := lb.SetNetworkInterfaces(`[{
		"name": "pdp_ip0",
		"index": 12,
		"type": "cellular",
		"facts": {
			"mtu": 1450,
			"flags": 19,
			"addresses": ["10.10.10.2/32", "2409:8900::2/64"]
		}
	}]`)
	if err != nil {
		t.Fatalf("SetNetworkInterfaces: %v", err)
	}
	lb.SetDefaultInterface("pdp_ip0", 12)
	lb.runtimeDiag.vpnIPv6TCPRejected.Add(2)
	lb.runtimeDiag.underlayDNSQueries.Add(10)
	lb.runtimeDiag.underlayDNSSuppressedAAAA.Add(3)
	lb.runtimeDiag.enterpriseDNSQueries.Add(4)
	lb.runtimeDiag.ruleSetRefreshSucceeded.Add(1)

	var decoded diagnostics
	if err := stdjson.Unmarshal([]byte(lb.Diagnostics()), &decoded); err != nil {
		t.Fatalf("unmarshal Diagnostics(): %v", err)
	}
	if decoded.DefaultInterfaceName != "pdp_ip0" ||
		decoded.DefaultInterfaceType != "cellular" ||
		!decoded.DefaultInterfaceIPv4 ||
		!decoded.DefaultInterfaceIPv6 {
		t.Fatalf("unexpected interface diagnostics: %+v", decoded)
	}
	if decoded.AnyConnectOutbound.IPv6TCPRejected != 2 ||
		decoded.UnderlayDNS.Queries != 10 ||
		decoded.UnderlayDNS.SuppressedAAAA != 3 ||
		decoded.EnterpriseDNS.Queries != 4 ||
		decoded.RuleSetRefresh.Succeeded != 1 {
		t.Fatalf("unexpected runtime counter diagnostics: %+v", decoded)
	}
}

type stubMobileDNSExchanger struct {
	exchange func(context.Context, *mDNS.Msg) (*mDNS.Msg, error)
}

func (s *stubMobileDNSExchanger) Exchange(ctx context.Context, msg *mDNS.Msg) (*mDNS.Msg, error) {
	return s.exchange(ctx, msg)
}

// Keep unused imports guard satisfied cleanly.
var _ adapter.DNSTransport = (*mobileUnderlayDNSTransport)(nil)
var _ net.Error = (*net.DNSError)(nil)
