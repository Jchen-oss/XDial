package libbox

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"sync/atomic"

	C "github.com/sagernet/sing-box/constant"

	mDNS "github.com/miekg/dns"
)

// runtimeDiagnostics holds bounded, privacy-safe atomic counters for one
// sing-box generation. Per ARCHITECTURE §5.2 it never records domains, IPs,
// URLs, credentials, or browsing history—only coarse counts and error classes.
type runtimeDiagnostics struct {
	vpnTCPDialErrors    atomic.Uint64
	vpnUDPDialErrors    atomic.Uint64
	vpnIPv6TCPRejected  atomic.Uint64
	vpnIPv6UDPRejected  atomic.Uint64
	vpnDNSResolveErrors atomic.Uint64

	underlayDNSQueries        atomic.Uint64
	underlayDNSTimeouts       atomic.Uint64
	underlayDNSErrors         atomic.Uint64
	underlayDNSSuppressedAAAA atomic.Uint64

	enterpriseDNSQueries   atomic.Uint64
	enterpriseDNSTimeouts  atomic.Uint64
	enterpriseDNSErrors    atomic.Uint64
	enterpriseDNSAuxErrors atomic.Uint64

	ruleSetRefreshSucceeded atomic.Uint64
	ruleSetRefreshFailed    atomic.Uint64
}

type anyConnectOutboundDiagnostics struct {
	TCPDialErrors    uint64 `json:"tcp_dial_errors"`
	UDPDialErrors    uint64 `json:"udp_dial_errors"`
	IPv6TCPRejected  uint64 `json:"ipv6_tcp_rejected"`
	IPv6UDPRejected  uint64 `json:"ipv6_udp_rejected"`
	DNSResolveErrors uint64 `json:"dns_resolve_errors"`
}

type underlayDNSDiagnostics struct {
	Queries        uint64 `json:"queries"`
	Timeouts       uint64 `json:"timeouts"`
	Errors         uint64 `json:"errors"`
	SuppressedAAAA uint64 `json:"suppressed_aaaa"`
}

type enterpriseDNSDiagnostics struct {
	Queries   uint64 `json:"queries"`
	Timeouts  uint64 `json:"timeouts"`
	Errors    uint64 `json:"errors"`
	AuxErrors uint64 `json:"aux_errors"`
}

type ruleSetRefreshDiagnostics struct {
	Succeeded uint64 `json:"succeeded"`
	Failed    uint64 `json:"failed"`
}

type runtimeDiagnosticsSnapshot struct {
	AnyConnectOutbound anyConnectOutboundDiagnostics
	UnderlayDNS        underlayDNSDiagnostics
	EnterpriseDNS      enterpriseDNSDiagnostics
	RuleSetRefresh     ruleSetRefreshDiagnostics
}

func (d *runtimeDiagnostics) snapshot() runtimeDiagnosticsSnapshot {
	if d == nil {
		return runtimeDiagnosticsSnapshot{}
	}
	return runtimeDiagnosticsSnapshot{
		AnyConnectOutbound: anyConnectOutboundDiagnostics{
			TCPDialErrors:    d.vpnTCPDialErrors.Load(),
			UDPDialErrors:    d.vpnUDPDialErrors.Load(),
			IPv6TCPRejected:  d.vpnIPv6TCPRejected.Load(),
			IPv6UDPRejected:  d.vpnIPv6UDPRejected.Load(),
			DNSResolveErrors: d.vpnDNSResolveErrors.Load(),
		},
		UnderlayDNS: underlayDNSDiagnostics{
			Queries:        d.underlayDNSQueries.Load(),
			Timeouts:       d.underlayDNSTimeouts.Load(),
			Errors:         d.underlayDNSErrors.Load(),
			SuppressedAAAA: d.underlayDNSSuppressedAAAA.Load(),
		},
		EnterpriseDNS: enterpriseDNSDiagnostics{
			Queries:   d.enterpriseDNSQueries.Load(),
			Timeouts:  d.enterpriseDNSTimeouts.Load(),
			Errors:    d.enterpriseDNSErrors.Load(),
			AuxErrors: d.enterpriseDNSAuxErrors.Load(),
		},
		RuleSetRefresh: ruleSetRefreshDiagnostics{
			Succeeded: d.ruleSetRefreshSucceeded.Load(),
			Failed:    d.ruleSetRefreshFailed.Load(),
		},
	}
}

func (d *runtimeDiagnostics) recordEnterpriseDNSError(question mDNS.Question, err error) {
	if d == nil || err == nil {
		return
	}
	d.enterpriseDNSErrors.Add(1)
	if isDiagnosticTimeoutError(err) {
		d.enterpriseDNSTimeouts.Add(1)
	}
	if isAuxiliaryDNSQuestion(question) {
		d.enterpriseDNSAuxErrors.Add(1)
	}
}

func isDiagnosticTimeoutError(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	var netErr net.Error
	return errors.As(err, &netErr) && netErr.Timeout()
}

func isAuxiliaryDNSQuestion(question mDNS.Question) bool {
	if question.Qclass != mDNS.ClassINET {
		return true
	}
	return question.Qtype != mDNS.TypeA && question.Qtype != mDNS.TypeAAAA
}

// interfaceAddressFamilyCapability reports whether a physical interface's
// observed address list contains a usable IPv4 address, a publicly routable
// global unicast IPv6 address (excluding link-local fe80::/10 and ULA fc00::/7),
// and/or a ULA IPv6 address (fc00::/7). When addresses is empty, all return
// false so callers fail open rather than assuming IPv6 is absent.
func interfaceAddressFamilyCapability(addresses []netip.Prefix) (hasIPv4 bool, hasGlobalIPv6 bool, hasULAIPv6 bool) {
	for _, prefix := range addresses {
		if !prefix.IsValid() {
			continue
		}
		addr := prefix.Addr().Unmap()
		if !addr.IsValid() || addr.IsUnspecified() || addr.IsLoopback() || addr.IsMulticast() {
			continue
		}
		if addr.Is4() {
			if !addr.IsLinkLocalUnicast() {
				hasIPv4 = true
			}
			continue
		}
		if addr.Is6() && addr.IsGlobalUnicast() {
			if addr.IsPrivate() {
				hasULAIPv6 = true
			} else {
				hasGlobalIPv6 = true
			}
		}
	}
	return hasIPv4, hasGlobalIPv6, hasULAIPv6
}

func interfaceTypeString(interfaceType C.InterfaceType) string {
	switch interfaceType {
	case C.InterfaceTypeWIFI:
		return "wifi"
	case C.InterfaceTypeCellular:
		return "cellular"
	case C.InterfaceTypeEthernet:
		return "ethernet"
	case C.InterfaceTypeOther:
		return "other"
	default:
		return ""
	}
}
