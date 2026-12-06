//go:build !windows

package libbox

import (
	"context"
	"crypto/x509"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/config"
	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/sing/service"
)

func TestCountryCodeParsers(t *testing.T) {
	for body, want := range map[string]string{
		"CN":     "CN",
		"hk\r\n": "HK",
		" NZ \n": "NZ",
	} {
		if got, err := parseAppleCountryCode([]byte(body)); err != nil || got != want {
			t.Errorf("apple %q = %q, %v; want %q", body, got, err, want)
		}
	}
	for _, body := range []string{"", "CHN", "C1", "<html>", "XX"} {
		if got, err := parseAppleCountryCode([]byte(body)); err == nil {
			t.Errorf("apple %q accepted as %q", body, got)
		}
	}
	trace := "fl=1\nip=203.0.113.9\nts=1\nloc=jp\ncolo=NRT\n"
	if got, err := parseCloudflareCountryCode([]byte(trace)); err != nil || got != "JP" {
		t.Errorf("cloudflare = %q, %v", got, err)
	}
	for _, body := range []string{"ip=203.0.113.9\n", "loc=XX\n", "loc=T1\n", "loc=\n"} {
		if got, err := parseCloudflareCountryCode([]byte(body)); err == nil {
			t.Errorf("cloudflare %q accepted as %q", body, got)
		}
	}
}

func TestAppleCountryEndpointUsesTheLineResolver(t *testing.T) {
	apple := outboundCountryProbeEndpoints[0]
	if apple.destination.Fqdn != "gspe1-ssl.ls.apple.com" || !apple.lineResolved {
		t.Fatalf("Apple endpoint must resolve through the probed Line: %+v", apple)
	}
	cloudflare := outboundCountryProbeEndpoints[1]
	if !cloudflare.destination.IsIP() || cloudflare.lineResolved {
		t.Fatalf("Cloudflare endpoint must stay numeric: %+v", cloudflare)
	}

	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprint(w, "CN")
	}))
	defer server.Close()
	pool := x509.NewCertPool()
	pool.AddCert(server.Certificate())
	// The Network Extension config has no native resolver; Direct resolves its
	// own hostnames with the route default resolver there.
	transport := newFakeMobileDNSTransport(config.MobilePublicDNSTag)
	ctx := service.ContextWith[adapter.DNSRouter](context.Background(),
		&addressTestDNSRouter{transport: transport, domain: "gspe1-ssl.ls.apple.com"})
	ctx = service.ContextWith[adapter.DNSTransportManager](ctx, &addressTestDNSManager{transport: transport})
	ctx = service.ContextWith[adapter.CertificateStore](ctx, &outboundTLSProbeTestCertificateStore{pool: pool})
	ctx, cancel := context.WithTimeout(ctx, time.Second)
	defer cancel()
	outbound := &addressTestOutbound{tag: "direct", target: server.Listener.Addr().String()}
	endpoint := outboundAddressProbeEndpoint{
		url:          server.URL,
		destination:  M.ParseSocksaddrHostPortStr("gspe1-ssl.ls.apple.com", "443"),
		lineResolved: true,
	}
	body, err := fetchOutboundProbe(ctx, outbound, endpoint, 1)
	if err != nil || !outbound.dialed {
		t.Fatalf("fetch=%q %v dialed=%v", body, err, outbound.dialed)
	}
	if code, err := apple.parse(body); err != nil || code != "CN" {
		t.Fatalf("parse=%q %v", code, err)
	}
}

func TestDirectLineResolverPrefersNativeThenNetworkExtension(t *testing.T) {
	native := newFakeMobileDNSTransport(config.TransparentNativeDNSTag)
	mobile := newFakeMobileDNSTransport(config.MobilePublicDNSTag)
	both := &directResolverTestManager{transports: map[string]adapter.DNSTransport{
		native.Tag(): native, mobile.Tag(): mobile,
	}}
	if transport, loaded := directLineResolver(both); !loaded || transport != native {
		t.Fatalf("transparent proxy must use the native resolver, got %v", transport)
	}
	onlyMobile := &directResolverTestManager{transports: map[string]adapter.DNSTransport{mobile.Tag(): mobile}}
	if transport, loaded := directLineResolver(onlyMobile); !loaded || transport != mobile {
		t.Fatalf("Network Extension must use its route default resolver, got %v", transport)
	}
	proxyOnly := &directResolverTestManager{transports: map[string]adapter.DNSTransport{
		"proxy-dns-node-a": newFakeMobileDNSTransport("proxy-dns-node-a"),
	}}
	if _, loaded := directLineResolver(proxyOnly); loaded {
		t.Fatal("Direct must never borrow another Line's resolver")
	}
}

type directResolverTestManager struct {
	adapter.DNSTransportManager
	transports map[string]adapter.DNSTransport
}

func (m *directResolverTestManager) Transport(tag string) (adapter.DNSTransport, bool) {
	transport, loaded := m.transports[tag]
	return transport, loaded
}

func TestProbeOutboundCountryRequiresARunningConnection(t *testing.T) {
	instance := &Libbox{}
	if _, err := instance.ProbeOutboundCountry("direct", 5_000); err == nil {
		t.Fatal("probe ran without a running connection")
	}
}

func TestProbeOutboundCountryEvidenceIsReturnedOnFailure(t *testing.T) {
	instance := &Libbox{}
	raw, err := instance.ProbeOutboundCountryEvidence("direct", 5_000)
	if err == nil {
		t.Fatal("probe ran without a running connection")
	}
	var evidence outboundCountryEvidence
	if jsonErr := json.Unmarshal([]byte(raw), &evidence); jsonErr != nil {
		t.Fatalf("evidence is not JSON: %q", raw)
	}
	if evidence.Code != "" || evidence.Endpoint != "" {
		t.Fatalf("failed probe reported a region: %+v", evidence)
	}
	for _, label := range []string{outboundCountryProbeEndpoints[0].label, outboundCountryProbeEndpoints[1].label} {
		if label == "" {
			t.Fatal("country endpoint has no diagnostic label")
		}
	}
}

func TestProbeOutboundCountryGivesAppleFullBudgetPastHalfTimeout(t *testing.T) {
	originalStagger := outboundCountryProbeStagger
	outboundCountryProbeStagger = 30 * time.Millisecond
	t.Cleanup(func() { outboundCountryProbeStagger = originalStagger })

	instance := New(nil)
	instance.platform.setDefaultInterface("test0", 1)
	if err := instance.StartStandalone(outboundProbeTestConfig); err != nil {
		t.Fatal(err)
	}
	defer instance.Stop()

	cfCancelled := make(chan struct{}, 1)
	var appleRemaining atomic.Int64
	instance.probeCountryFetchFunc = func(
		ctx context.Context,
		_ adapter.Outbound,
		endpoint outboundAddressProbeEndpoint,
		remainingEndpoints int,
	) ([]byte, error) {
		if endpoint.destination.Fqdn == "gspe1-ssl.ls.apple.com" {
			appleRemaining.Store(int64(remainingEndpoints))
			// Finish after more than half of the 500ms budget (old code cut Apple off at 250ms).
			select {
			case <-time.After(320 * time.Millisecond):
				return []byte("CN\n"), nil
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}
		<-ctx.Done()
		cfCancelled <- struct{}{}
		return nil, ctx.Err()
	}

	raw, err := instance.ProbeOutboundCountryEvidence("direct", 500)
	if err != nil {
		t.Fatalf("slow Apple probe failed: %v (raw=%s)", err, raw)
	}
	if appleRemaining.Load() != 1 {
		t.Fatalf("Apple endpoint remainingEndpoints = %d, want 1 (full budget)", appleRemaining.Load())
	}
	var evidence outboundCountryEvidence
	if err := json.Unmarshal([]byte(raw), &evidence); err != nil {
		t.Fatalf("unmarshal evidence: %v", err)
	}
	if evidence.Code != "CN" || evidence.Endpoint != "apple-gcc" {
		t.Fatalf("unexpected evidence: %+v", evidence)
	}
	if len(evidence.Attempts) != 0 {
		t.Fatalf("cancelled fallback must not be recorded as a failure: %+v", evidence)
	}
	select {
	case <-cfCancelled:
	case <-time.After(time.Second):
		t.Fatal("winning Apple probe did not cancel the staggered Cloudflare attempt")
	}
}

func TestProbeOutboundCountryFastAppleSkipsCloudflare(t *testing.T) {
	originalStagger := outboundCountryProbeStagger
	outboundCountryProbeStagger = 300 * time.Millisecond
	t.Cleanup(func() { outboundCountryProbeStagger = originalStagger })

	instance := New(nil)
	instance.platform.setDefaultInterface("test0", 1)
	if err := instance.StartStandalone(outboundProbeTestConfig); err != nil {
		t.Fatal(err)
	}
	defer instance.Stop()

	var cfCalls atomic.Int32
	instance.probeCountryFetchFunc = func(
		_ context.Context,
		_ adapter.Outbound,
		endpoint outboundAddressProbeEndpoint,
		_ int,
	) ([]byte, error) {
		if endpoint.destination.Fqdn == "gspe1-ssl.ls.apple.com" {
			return []byte("CN"), nil
		}
		cfCalls.Add(1)
		return []byte("loc=US\n"), nil
	}

	raw, err := instance.ProbeOutboundCountryEvidence("direct", 1_000)
	if err != nil {
		t.Fatalf("fast Apple probe failed: %v", err)
	}
	var evidence outboundCountryEvidence
	if err := json.Unmarshal([]byte(raw), &evidence); err != nil {
		t.Fatalf("unmarshal evidence: %v", err)
	}
	if evidence.Code != "CN" || evidence.Endpoint != "apple-gcc" || cfCalls.Load() != 0 {
		t.Fatalf("expected apple-gcc without calling cloudflare: evidence=%+v cfCalls=%d", evidence, cfCalls.Load())
	}
}

func TestProbeOutboundCountryEarlyAppleFailureFallsBackImmediately(t *testing.T) {
	originalStagger := outboundCountryProbeStagger
	outboundCountryProbeStagger = 2 * time.Second
	t.Cleanup(func() { outboundCountryProbeStagger = originalStagger })

	instance := New(nil)
	instance.platform.setDefaultInterface("test0", 1)
	if err := instance.StartStandalone(outboundProbeTestConfig); err != nil {
		t.Fatal(err)
	}
	defer instance.Stop()

	instance.probeCountryFetchFunc = func(
		_ context.Context,
		_ adapter.Outbound,
		endpoint outboundAddressProbeEndpoint,
		_ int,
	) ([]byte, error) {
		if endpoint.destination.Fqdn == "gspe1-ssl.ls.apple.com" {
			return nil, newOutboundAddressProbeError("dns-failed", fmt.Errorf("lookup failed"))
		}
		return []byte("fl=1\nloc=NZ\n"), nil
	}

	started := time.Now()
	raw, err := instance.ProbeOutboundCountryEvidence("direct", 5_000)
	elapsed := time.Since(started)
	if err != nil {
		t.Fatalf("fallback failed: %v", err)
	}
	if elapsed > 500*time.Millisecond {
		t.Fatalf("fallback waited for stagger instead of starting immediately: %v", elapsed)
	}
	var evidence outboundCountryEvidence
	if err := json.Unmarshal([]byte(raw), &evidence); err != nil {
		t.Fatalf("unmarshal evidence: %v", err)
	}
	if evidence.Code != "NZ" || evidence.Endpoint != "cloudflare-trace" ||
		len(evidence.Attempts) != 1 || evidence.Attempts[0] != "apple-gcc:dns-failed" {
		t.Fatalf("unexpected fallback evidence: %+v", evidence)
	}
}

func TestProbeOutboundCountryCloudflareWinsAfterStaggerAndCancelsSlowApple(t *testing.T) {
	originalStagger := outboundCountryProbeStagger
	outboundCountryProbeStagger = 30 * time.Millisecond
	t.Cleanup(func() { outboundCountryProbeStagger = originalStagger })

	instance := New(nil)
	instance.platform.setDefaultInterface("test0", 1)
	if err := instance.StartStandalone(outboundProbeTestConfig); err != nil {
		t.Fatal(err)
	}
	defer instance.Stop()

	appleCancelled := make(chan struct{}, 1)
	instance.probeCountryFetchFunc = func(
		ctx context.Context,
		_ adapter.Outbound,
		endpoint outboundAddressProbeEndpoint,
		_ int,
	) ([]byte, error) {
		if endpoint.destination.Fqdn == "gspe1-ssl.ls.apple.com" {
			<-ctx.Done()
			appleCancelled <- struct{}{}
			return nil, ctx.Err()
		}
		return []byte("fl=1\nloc=SG\n"), nil
	}

	raw, err := instance.ProbeOutboundCountryEvidence("direct", 1_000)
	if err != nil {
		t.Fatalf("staggered cloudflare win failed: %v", err)
	}
	var evidence outboundCountryEvidence
	if err := json.Unmarshal([]byte(raw), &evidence); err != nil {
		t.Fatalf("unmarshal evidence: %v", err)
	}
	if evidence.Code != "SG" || evidence.Endpoint != "cloudflare-trace" {
		t.Fatalf("unexpected evidence: %+v", evidence)
	}
	select {
	case <-appleCancelled:
	case <-time.After(time.Second):
		t.Fatal("winning Cloudflare probe did not cancel the slow Apple attempt")
	}
}

func TestProbeOutboundCountryStopCancelsAndWaitsForLease(t *testing.T) {
	originalStagger := outboundCountryProbeStagger
	outboundCountryProbeStagger = 2 * time.Second
	t.Cleanup(func() { outboundCountryProbeStagger = originalStagger })

	instance := New(nil)
	instance.platform.setDefaultInterface("test0", 1)
	if err := instance.StartStandalone(outboundProbeTestConfig); err != nil {
		t.Fatal(err)
	}

	entered := make(chan struct{})
	cancelled := make(chan struct{})
	release := make(chan struct{})
	instance.probeCountryFetchFunc = func(
		ctx context.Context,
		_ adapter.Outbound,
		_ outboundAddressProbeEndpoint,
		_ int,
	) ([]byte, error) {
		close(entered)
		<-ctx.Done()
		close(cancelled)
		<-release
		return []byte("CN"), nil
	}

	probeDone := make(chan error, 1)
	go func() {
		_, err := instance.ProbeOutboundCountry("direct", 10_000)
		probeDone <- err
	}()
	select {
	case <-entered:
	case <-time.After(time.Second):
		t.Fatal("country probe did not start")
	}

	stopDone := make(chan error, 1)
	go func() { stopDone <- instance.Stop() }()
	select {
	case <-cancelled:
	case <-time.After(time.Second):
		t.Fatal("Stop did not cancel country probe")
	}
	select {
	case err := <-stopDone:
		t.Fatalf("Stop returned before country probe released its lease: %v", err)
	case <-time.After(50 * time.Millisecond):
	}
	close(release)
	select {
	case err := <-probeDone:
		if err == nil || !strings.Contains(err.Error(), "connection changed") {
			t.Fatalf("stale country result was accepted: %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("country probe did not finish")
	}
	select {
	case err := <-stopDone:
		if err != nil {
			t.Fatalf("Stop: %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("Stop did not complete after lease release")
	}
}

func TestProbeOutboundCountryTimeoutReportsTimeoutCode(t *testing.T) {
	originalStagger := outboundCountryProbeStagger
	outboundCountryProbeStagger = 30 * time.Millisecond
	t.Cleanup(func() { outboundCountryProbeStagger = originalStagger })

	instance := New(nil)
	instance.platform.setDefaultInterface("test0", 1)
	if err := instance.StartStandalone(outboundProbeTestConfig); err != nil {
		t.Fatal(err)
	}
	defer instance.Stop()

	instance.probeCountryFetchFunc = func(
		ctx context.Context,
		_ adapter.Outbound,
		_ outboundAddressProbeEndpoint,
		_ int,
	) ([]byte, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}

	raw, err := instance.ProbeOutboundCountryEvidence("direct", 500)
	if err == nil {
		t.Fatal("timed out country probe unexpectedly succeeded")
	}
	if !strings.Contains(err.Error(), "timeout") {
		t.Fatalf("expected timeout code in error, got: %v", err)
	}
	var evidence outboundCountryEvidence
	if unmarshalErr := json.Unmarshal([]byte(raw), &evidence); unmarshalErr != nil {
		t.Fatalf("unmarshal evidence: %v", unmarshalErr)
	}
	if len(evidence.Attempts) != 2 ||
		evidence.Attempts[0] != "apple-gcc:timeout" ||
		evidence.Attempts[1] != "cloudflare-trace:timeout" {
		t.Fatalf("unexpected timeout attempts: %+v", evidence.Attempts)
	}
}
