package libbox

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"strings"
	"time"

	"github.com/sagernet/sing-box/adapter"
	boxC "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing/service"

	mDNS "github.com/miekg/dns"
)

const (
	typeMobileUnderlayDNS        = "xdial-underlay"
	mobileUnderlayAddressTimeout = 5 * time.Second
	mobileUnderlayIPv6Timeout    = 2 * time.Second
	mobileUnderlayRecordTimeout  = 1500 * time.Millisecond
	mobileUnderlayAddressSlots   = 64
	mobileUnderlayIPv6Slots      = 64
	mobileUnderlayRecordSlots    = 32
	mobileUnderlayDNSBufBytes    = 4096
)

var (
	errMobileUnderlayDNSNoData      = errors.New("mobile underlay DNS returned no data")
	errMobileUnderlayDNSUnavailable = errors.New("mobile underlay DNS interface is unavailable")
	mobileUnderlayAddressSemaphore  = make(chan struct{}, mobileUnderlayAddressSlots)
	mobileUnderlayIPv6Semaphore     = make(chan struct{}, mobileUnderlayIPv6Slots)
	mobileUnderlayRecordSemaphore   = make(chan struct{}, mobileUnderlayRecordSlots)
)

func mobileUnderlayQueryBudget(question mDNS.Question) (chan struct{}, time.Duration) {
	if question.Qclass == mDNS.ClassINET {
		switch question.Qtype {
		case mDNS.TypeA:
			return mobileUnderlayAddressSemaphore, mobileUnderlayAddressTimeout
		case mDNS.TypeAAAA:
			// Isolate IPv6 address lookups from IPv4 so stalled or dropped AAAA
			// queries cannot starve A lookups on IPv4-only or degraded resolvers.
			return mobileUnderlayIPv6Semaphore, mobileUnderlayIPv6Timeout
		}
	}
	// Isolate auxiliary RR queries (such as HTTPS/Type 65 emitted by iOS for every
	// host) into their own shorter-timeout pool so domestic resolvers that drop or
	// stall Type 65 cannot starve A/AAAA lookups.
	return mobileUnderlayRecordSemaphore, mobileUnderlayRecordTimeout
}

type mobileUnderlayDNSServerOptions struct {
	Fallback string `json:"fallback,omitempty"`
}

type underlayLookupResult struct {
	addresses []netip.Addr
	ttl       uint32
	records   []mDNS.RR
}

// mobileUnderlayDNSTransport resolves Direct-bound names through the live
// physical Underlay interface on Apple Network Extensions using interface-scoped
// DNS-SD lookups, avoiding loops back into the tunnel's 198.18.0.2 DNS
// and following Wi-Fi / cellular changes published by NWPathMonitor.
//
// On non-Darwin platforms (e.g. Linux tests), it delegates to the configured
// fallback transport.
type mobileUnderlayDNSTransport struct {
	dns.TransportAdapter

	networkManager     adapter.NetworkManager
	transportManager   adapter.DNSTransportManager
	fallbackTag        string
	fallback           adapter.DNSTransport
	diag               *runtimeDiagnostics
	lookup             func(ctx context.Context, interfaceIndex int, question mDNS.Question, timeout time.Duration) (underlayLookupResult, error)
	interfaceIndex     func() int
	interfaceAddresses func() []netip.Prefix
}

func registerMobileUnderlayDNSTransport(registry *dns.TransportRegistry) {
	dns.RegisterTransport[mobileUnderlayDNSServerOptions](
		registry,
		typeMobileUnderlayDNS,
		newMobileUnderlayDNSTransport,
	)
}

func newMobileUnderlayDNSTransport(
	ctx context.Context,
	_ log.ContextLogger,
	tag string,
	options mobileUnderlayDNSServerOptions,
) (adapter.DNSTransport, error) {
	fallbackTag := strings.TrimSpace(options.Fallback)
	var dependencies []string
	if fallbackTag != "" {
		dependencies = []string{fallbackTag}
	}
	return &mobileUnderlayDNSTransport{
		TransportAdapter: dns.NewTransportAdapter(typeMobileUnderlayDNS, tag, dependencies),
		networkManager:   service.FromContext[adapter.NetworkManager](ctx),
		transportManager: service.FromContext[adapter.DNSTransportManager](ctx),
		fallbackTag:      fallbackTag,
		diag:             service.FromContext[*runtimeDiagnostics](ctx),
	}, nil
}

func (t *mobileUnderlayDNSTransport) Start(stage adapter.StartStage) error {
	if stage != adapter.StartStateInitialize {
		return nil
	}
	if t.fallbackTag == "" {
		return nil
	}
	if t.transportManager == nil {
		return fmt.Errorf("mobile underlay DNS transport manager is unavailable")
	}
	fallback, loaded := t.transportManager.Transport(t.fallbackTag)
	if !loaded {
		return fmt.Errorf("mobile underlay DNS fallback %q is unavailable", t.fallbackTag)
	}
	t.fallback = fallback
	return nil
}

func (t *mobileUnderlayDNSTransport) Close() error {
	t.fallback = nil
	return nil
}

func (t *mobileUnderlayDNSTransport) Reset() {}

func (t *mobileUnderlayDNSTransport) currentInterfaceSnapshot() (int, []netip.Prefix) {
	if t.interfaceIndex != nil {
		var addresses []netip.Prefix
		if t.interfaceAddresses != nil {
			addresses = t.interfaceAddresses()
		}
		return t.interfaceIndex(), addresses
	}
	if t.networkManager == nil {
		return 0, nil
	}
	iface := t.networkManager.DefaultNetworkInterface()
	if iface == nil || iface.Index <= 0 {
		return 0, nil
	}
	return iface.Index, iface.Addresses
}

func (t *mobileUnderlayDNSTransport) Exchange(ctx context.Context, message *mDNS.Msg) (*mDNS.Msg, error) {
	if message == nil || len(message.Question) != 1 {
		return nil, os.ErrInvalid
	}
	if !mobileUnderlayUsesNativeScopedResolver() && t.lookup == nil {
		if t.fallback == nil {
			return nil, errMobileUnderlayDNSUnavailable
		}
		return t.fallback.Exchange(ctx, message)
	}
	return t.exchangeScoped(ctx, message)
}

func (t *mobileUnderlayDNSTransport) ExchangeAsync(
	ctx context.Context,
	message *mDNS.Msg,
	callback func(response *mDNS.Msg, err error),
) {
	go func() {
		response, err := t.Exchange(ctx, message)
		callback(response, err)
	}()
}

func (t *mobileUnderlayDNSTransport) exchangeScoped(ctx context.Context, message *mDNS.Msg) (*mDNS.Msg, error) {
	question := message.Question[0]
	if t.diag != nil {
		t.diag.underlayDNSQueries.Add(1)
	}
	ifaceIndex, ifaceAddresses := t.currentInterfaceSnapshot()
	if ifaceIndex <= 0 {
		// Never fall back to kDNSServiceInterfaceIndexAny (0), which would route
		// back into the Network Extension's 198.18.0.2 DNS and loop.
		if t.diag != nil {
			t.diag.underlayDNSErrors.Add(1)
		}
		return nil, errMobileUnderlayDNSUnavailable
	}
	// Because NEPacketTunnelNetworkSettings always attaches fd00::1 + ::/0 to
	// capture IPv6 fail-closed, iOS apps emit AAAA queries even when the live
	// physical Underlay only has IPv4 (or IPv4 + fe80:: / ULA fc00::/7).
	// - IPv4-only (no global IPv6 and no ULA): answer NODATA immediately instead
	//   of returning unreachable AAAA records or stalling on a broken IPv6 path.
	// - IPv4 + ULA (no global IPv6): still consult the underlay resolver so local
	//   ULA IPv6 destinations stay resolvable, while filtering out unreachable
	//   public global unicast AAAA answers.
	// - Dual-stack (e.g. 5G with 2000::/3), IPv6-only, and unknown address sets
	//   remain untouched.
	filterGlobalAAAA := false
	if question.Qclass == mDNS.ClassINET && question.Qtype == mDNS.TypeAAAA {
		hasIPv4, hasGlobalIPv6, hasULAIPv6 := interfaceAddressFamilyCapability(ifaceAddresses)
		if hasIPv4 && !hasGlobalIPv6 {
			if !hasULAIPv6 {
				if t.diag != nil {
					t.diag.underlayDNSSuppressedAAAA.Add(1)
				}
				return dns.FixedResponseStatus(message, mDNS.RcodeSuccess), nil
			}
			filterGlobalAAAA = true
		}
	}
	semaphore, timeout := mobileUnderlayQueryBudget(question)
	select {
	case semaphore <- struct{}{}:
		defer func() { <-semaphore }()
	case <-ctx.Done():
		if t.diag != nil {
			t.diag.underlayDNSErrors.Add(1)
			if isDiagnosticTimeoutError(ctx.Err()) {
				t.diag.underlayDNSTimeouts.Add(1)
			}
		}
		return nil, ctx.Err()
	}
	if deadline, hasDeadline := ctx.Deadline(); hasDeadline {
		remaining := time.Until(deadline)
		if remaining <= 0 {
			if t.diag != nil {
				t.diag.underlayDNSErrors.Add(1)
				t.diag.underlayDNSTimeouts.Add(1)
			}
			return nil, ctx.Err()
		}
		if remaining < timeout {
			timeout = remaining
		}
	}
	lookup := t.lookup
	if lookup == nil {
		lookup = darwinScopedDNSServiceLookup
	}
	result, err := lookup(ctx, ifaceIndex, question, timeout)
	if err != nil {
		var rcodeErr dns.RcodeError
		if errors.As(err, &rcodeErr) {
			return dns.FixedResponseStatus(message, int(rcodeErr)), nil
		}
		if errors.Is(err, errMobileUnderlayDNSNoData) {
			return dns.FixedResponseStatus(message, mDNS.RcodeSuccess), nil
		}
		if t.diag != nil {
			t.diag.underlayDNSErrors.Add(1)
			if isDiagnosticTimeoutError(err) {
				t.diag.underlayDNSTimeouts.Add(1)
			}
		}
		return nil, err
	}
	if len(result.records) > 0 {
		records := result.records
		if filterGlobalAAAA {
			filtered, dropped, remainingAAAA := filterGlobalAAAARecords(records)
			if dropped {
				if t.diag != nil {
					t.diag.underlayDNSSuppressedAAAA.Add(1)
				}
				if remainingAAAA == 0 {
					return dns.FixedResponseStatus(message, mDNS.RcodeSuccess), nil
				}
				records = filtered
			}
		}
		response := new(mDNS.Msg).SetReply(message)
		response.RecursionAvailable = true
		response.Answer = records
		return response, nil
	}
	addresses := result.addresses
	if filterGlobalAAAA {
		filtered, dropped := filterGlobalAAAAAddresses(addresses)
		if dropped {
			if t.diag != nil {
				t.diag.underlayDNSSuppressedAAAA.Add(1)
			}
			if len(filtered) == 0 {
				return dns.FixedResponseStatus(message, mDNS.RcodeSuccess), nil
			}
			addresses = filtered
		}
	}
	ttl := result.ttl
	if ttl == 0 {
		ttl = boxC.DefaultDNSTTL
	}
	return dns.FixedResponse(message.Id, question, addresses, ttl), nil
}

func isPublicGlobalIPv6(addr netip.Addr) bool {
	addr = addr.Unmap()
	return addr.IsValid() && addr.Is6() && addr.IsGlobalUnicast() && !addr.IsPrivate()
}

func filterGlobalAAAAAddresses(addresses []netip.Addr) ([]netip.Addr, bool) {
	var filtered []netip.Addr
	dropped := false
	for _, addr := range addresses {
		if isPublicGlobalIPv6(addr) {
			dropped = true
			continue
		}
		filtered = append(filtered, addr)
	}
	return filtered, dropped
}

func filterGlobalAAAARecords(records []mDNS.RR) ([]mDNS.RR, bool, int) {
	filtered := make([]mDNS.RR, 0, len(records))
	dropped := false
	remainingAAAA := 0
	for _, rr := range records {
		if aaaa, ok := rr.(*mDNS.AAAA); ok {
			if addr, valid := netip.AddrFromSlice(aaaa.AAAA); valid && isPublicGlobalIPv6(addr) {
				dropped = true
				continue
			}
			remainingAAAA++
		}
		filtered = append(filtered, rr)
	}
	return filtered, dropped, remainingAAAA
}

var _ adapter.DNSTransport = (*mobileUnderlayDNSTransport)(nil)
