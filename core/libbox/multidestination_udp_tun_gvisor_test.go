//go:build with_gvisor && !windows

package libbox

import (
	"context"
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"testing"
	"time"

	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/sing-box/option"
	singtun "github.com/sagernet/sing-tun"
	M "github.com/sagernet/sing/common/metadata"
)

func discoverGlobalUnicastIPv4Interface(t *testing.T) (net.Interface, netip.Addr) {
	t.Helper()
	interfaces, err := net.Interfaces()
	if err != nil {
		t.Fatalf("list interfaces: %v", err)
	}
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, raw := range addrs {
			ipNet, ok := raw.(*net.IPNet)
			if !ok {
				continue
			}
			addr, ok := netip.AddrFromSlice(ipNet.IP)
			if !ok {
				continue
			}
			addr = addr.Unmap()
			if !addr.Is4() || !addr.IsGlobalUnicast() {
				continue
			}
			// Verify we can actually bind UDP on this address.
			probe, err := net.ListenUDP("udp4", &net.UDPAddr{IP: addr.AsSlice()})
			if err != nil {
				continue
			}
			_ = probe.Close()
			return iface, addr
		}
	}
	t.Skip("no usable non-loopback IPv4 interface available for gVisor TUN UDP test")
	return net.Interface{}, netip.Addr{}
}

func readTUNUDP(t *testing.T, device *fakeGVisorTun, wantDstPort uint16, timeout time.Duration) (M.Socksaddr, []byte) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	for {
		pkt := device.ep.ReadContext(ctx)
		if pkt == nil {
			t.Fatalf("timed out waiting for TUN UDP reply to port %d", wantDstPort)
			return M.Socksaddr{}, nil
		}
		view := pkt.ToView()
		raw := append([]byte(nil), view.AsSlice()...)
		view.Release()
		pkt.DecRef()
		if len(raw) < header.IPv4MinimumSize+header.UDPMinimumSize {
			continue
		}
		ip := header.IPv4(raw)
		if ip.TransportProtocol() != header.UDPProtocolNumber {
			continue
		}
		headerLen := int(ip.HeaderLength())
		if len(raw) < headerLen+header.UDPMinimumSize {
			continue
		}
		udp := header.UDP(raw[headerLen:])
		if udp.DestinationPort() != wantDstPort {
			continue
		}
		src := M.SocksaddrFrom(netip.AddrFrom4(ip.SourceAddress().As4()), udp.SourcePort())
		payload := append([]byte(nil), udp.Payload()...)
		return src, payload
	}
}

// Verify iOS/tvOS/Android gVisor TUN multi-destination UDP routing and Full-Cone
// Direct EIM:
//  1. A first datagram to a non-direct outbound (e.g. proxied TURN) does NOT pin
//     subsequent STUN/peer datagrams from the same client UDP socket to that outbound.
//  2. All direct destinations from the same client UDP socket share one outbound
//     UDP port (Endpoint-Independent Mapping) and accept unsolicited peer packets
//     with exact remote source address preservation (Endpoint-Independent Filtering).
//  3. Separate client UDP sockets get isolated outbound ports.
//  4. A rejected first destination on a client UDP socket does not poison later
//     destinations sent from the same socket.
func TestGVisorTUNUDPMultipleDestinationsAndDirectEIM(t *testing.T) {
	iface, hostIP := discoverGlobalUnicastIPv4Interface(t)

	newObservedServer := func(label byte) (*net.UDPConn, M.Socksaddr, chan net.Addr) {
		t.Helper()
		conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: hostIP.AsSlice()})
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = conn.Close() })
		seen := make(chan net.Addr, 8)
		go func() {
			var buf [2048]byte
			for {
				n, from, err := conn.ReadFromUDP(buf[:])
				if err != nil {
					return
				}
				seen <- from
				reply := append([]byte{label, ':'}, buf[:n]...)
				_, _ = conn.WriteToUDP(reply, from)
			}
		}()
		return conn, M.SocksaddrFromNet(conn.LocalAddr()), seen
	}

	_, stunA, seenA := newObservedServer('A')
	_, stunB, seenB := newObservedServer('B')
	_, otherLine, seenOther := newObservedServer('X')

	unsolicitedPeer, err := net.ListenUDP("udp4", &net.UDPAddr{IP: hostIP.AsSlice()})
	if err != nil {
		t.Fatal(err)
	}
	defer unsolicitedPeer.Close()
	unsolicitedAddr := M.SocksaddrFromNet(unsolicitedPeer.LocalAddr())

	relayPort, assertRelayed := startUDPTestRelay(t)
	rejectedPort := freeFlowCorrectionPort(t)
	config := fmt.Sprintf(`{
		"log":{"disabled":true},
		"inbounds":[{"type":"tun","tag":"tun-in","address":["198.18.0.1/15"],"mtu":4064,"stack":"gvisor"}],
		"outbounds":[
			{"type":"direct","tag":"direct"},
			{"type":"shadowsocks","tag":"other-line","server":"127.0.0.1","server_port":%d,
				"method":"aes-128-gcm","password":"fixture"}
		],
		"route":{
			"rules":[
				{"port":%d,"action":"reject"},
				{"port":%d,"action":"route","outbound":"other-line"}
			],
			"final":"direct"
		}
	}`, relayPort, rejectedPort, otherLine.Port)

	for _, stableIngress := range []bool{false, true} {
		t.Run(fmt.Sprintf("stable-packet-ingress=%t", stableIngress), func(t *testing.T) {
			fakeTun := newFakeGVisorTun(4064)
			runtime := New(nil)
			runtime.SetTunOpener(func(*singtun.Options, option.TunPlatformOptions) (singtun.Tun, error) {
				return fakeTun, nil
			})
			if stableIngress {
				if err := runtime.SetStablePacketIngress(true); err != nil {
					t.Fatalf("enable stable packet ingress: %v", err)
				}
			}
			runtime.SetDefaultInterface(iface.Name, iface.Index)
			if err := runtime.SetNetworkInterfaces(`[{"name":` + strconv.Quote(iface.Name) + `,"index":` +
				strconv.Itoa(iface.Index) + `,"type":"wifi"}]`); err != nil {
				t.Fatalf("set platform interfaces: %v", err)
			}
			if err := runtime.StartStandalone(config); err != nil {
				t.Fatalf("start gVisor TUN runtime: %v", err)
			}
			defer runtime.Stop()

			observer := &udpRouteObserver{routes: make(chan udpRouteObservation, 16)}
			runtime.box.Router().AppendTracker(observer)

			clientIP := tcpip.AddrFrom4([4]byte{198, 18, 0, 10})
			inject := func(srcPort uint16, dst M.Socksaddr, payload string) {
				t.Helper()
				dstIP := tcpip.AddrFrom4(dst.Addr.As4())
				fakeTun.injectInbound(buildUDPPacket(clientIP, dstIP, srcPort, dst.Port, []byte(payload)))
			}
			roundTrip := func(srcPort uint16, dst M.Socksaddr, payload, wantReply string) {
				t.Helper()
				inject(srcPort, dst, payload)
				from, got := readTUNUDP(t, fakeTun, srcPort, 5*time.Second)
				if from.Unwrap() != dst.Unwrap() || string(got) != wantReply {
					t.Fatalf("TUN reply on port %d for %s: got %q from %s, want %q from %s", srcPort, dst, string(got), from, wantReply, dst)
				}
			}

			const clientPort1 uint16 = 50000
			// 1. Send to non-direct outbound FIRST (reproducing WebRTC TURN-first pinning).
			roundTrip(clientPort1, otherLine, "turn-first", "X:turn-first")
			assertRelayed(t, otherLine)
			fromOther := <-seenOther

			// 2. Subsequent direct destinations on the SAME TUN client port must route to
			//    "direct" (NOT other-line) and share ONE outbound UDP port (Full-Cone EIM).
			roundTrip(clientPort1, stunA, "stun-a", "A:stun-a")
			fromA := <-seenA
			if fromA.String() == fromOther.String() {
				t.Fatalf("direct target reused other-line socket %s", fromOther)
			}

			roundTrip(clientPort1, stunB, "stun-b", "B:stun-b")
			fromB := <-seenB
			if fromB.String() != fromA.String() {
				t.Fatalf("direct UDP source mapping varied across TUN destinations: stunA saw %s, stunB saw %s", fromA, fromB)
			}

			// 3. Unsolicited peer packet to the mapped direct port must arrive back through
			//    gVisor TUN with the unsolicited peer's exact source IP:port (Full-Cone EIF).
			if _, err := unsolicitedPeer.WriteToUDP([]byte("tun-punch"), fromA.(*net.UDPAddr)); err != nil {
				t.Fatalf("send unsolicited packet: %v", err)
			}
			punchFrom, punchPayload := readTUNUDP(t, fakeTun, clientPort1, 5*time.Second)
			if punchFrom.Unwrap() != unsolicitedAddr.Unwrap() || string(punchPayload) != "tun-punch" {
				t.Fatalf("unsolicited TUN packet: got %q from %s, want %q from %s", string(punchPayload), punchFrom, "tun-punch", unsolicitedAddr)
			}

			// Verify per-destination routing decisions for clientPort1.
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			gotOutbounds := map[M.Socksaddr]string{}
			for range 3 {
				select {
				case route := <-observer.routes:
					gotOutbounds[route.metadata.Destination.Unwrap()] = route.outbound
				case <-ctx.Done():
					t.Fatal("missing per-destination TUN route observation")
				}
			}
			if gotOutbounds[otherLine.Unwrap()] != "other-line" ||
				gotOutbounds[stunA.Unwrap()] != "direct" ||
				gotOutbounds[stunB.Unwrap()] != "direct" {
				t.Fatalf("unexpected TUN per-destination outbounds: %+v", gotOutbounds)
			}

			// 4. Separate TUN client socket must get its own direct outbound UDP port.
			const clientPort2 uint16 = 50001
			roundTrip(clientPort2, stunA, "client2", "A:client2")
			fromClient2 := <-seenA
			if fromClient2.String() == fromA.String() {
				t.Fatalf("separate TUN client sockets unexpectedly shared direct port %s", fromA)
			}

			// 5. A rejected first destination on a client socket must not poison later
			//    destinations sent from that same socket.
			const clientPort3 uint16 = 50002
			inject(clientPort3, M.SocksaddrFrom(hostIP, uint16(rejectedPort)), "blocked")
			roundTrip(clientPort3, stunA, "after-reject", "A:after-reject")
			<-seenA
		})
	}
}
