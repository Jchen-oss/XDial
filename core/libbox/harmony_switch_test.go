//go:build harmony && with_gvisor && !windows

package libbox

import (
	"fmt"
	"net"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	M "github.com/sagernet/sing/common/metadata"
)

func TestHarmonySwitchKeepsTUNAndMovesNewUDP(t *testing.T) {
	iface, ip := discoverGlobalUnicastIPv4Interface(t)
	server, err := net.ListenUDP("udp4", &net.UDPAddr{IP: ip.AsSlice()})
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	dst := M.SocksaddrFromNet(server.LocalAddr())
	port, relayed := startUDPTestRelay(t)
	raw := fmt.Sprintf(`{"lines":[{"id":"direct","type":"direct","enabled":true},{"id":"ss","type":"shadowsocks","enabled":true,"ss_server":"127.0.0.1","ss_port":%d,"ss_password":"fixture","ss_method":"aes-128-gcm"}],
 "rule_sets":[{"id":"test","type":"manual","enabled":true,"cidrs":["%s/32"]}],
 "scenarios":[{"id":"one","default_line_id":"direct"},{"id":"two","default_line_id":"direct","bindings":[{"rule_set_id":"test","line_id":"ss"}]}],"active_scenario_id":"one"}`, port, ip)
	target := strings.Replace(raw, `"active_scenario_id":"one"`, `"active_scenario_id":"two"`, 1)
	interfaces := fmt.Sprintf(`[{"name":%q,"index":%d,"type":"wifi","facts":{"mtu":1500,"flags":17,"addresses":["%s/24"]}}]`, iface.Name, iface.Index, ip)
	l := New(nil)
	defer l.Stop()
	if err = l.SetNetworkInterfaces(interfaces); err != nil {
		t.Fatal(err)
	}
	l.SetDefaultInterface(iface.Name, iface.Index)
	if err = l.SetSocketProtector(&testSocketProtector{}); err != nil {
		t.Fatal(err)
	}
	if err = l.SetStablePacketIngress(true); err != nil {
		t.Fatal(err)
	}
	dev := newFakeGVisorTun(1500)
	opens := 0
	l.SetTunOpener(func(*tun.Options, option.TunPlatformOptions) (tun.Tun, error) { opens++; return dev, nil })
	base := t.TempDir()
	const dns = `["192.0.2.53"]`
	compiled, err := l.PrepareAndroidConfig(raw, dns, base, nil)
	if err != nil {
		t.Fatal(err)
	}
	compiled = regexp.MustCompile(`"mtu":\s*4064`).ReplaceAllString(compiled, `"mtu":1500`)
	if err = l.StartAndroidSession(raw, compiled, nil); err != nil {
		t.Fatal(err)
	}
	send := func(src uint16) {
		t.Helper()
		dev.injectInbound(buildUDPPacket(tcpip.AddrFrom4([4]byte{198, 18, 0, 10}), tcpip.AddrFrom4(ip.As4()), src, dst.Port, []byte("probe")))
		server.SetReadDeadline(time.Now().Add(3 * time.Second))
		var b [16]byte
		n, _, err := server.ReadFromUDP(b[:])
		if err != nil || string(b[:n]) != "probe" {
			t.Fatalf("UDP %d: %v", src, err)
		}
	}
	prepare := func(mtu uint32) error {
		return l.PrepareHarmonySwitch(target, dns, base, interfaces, iface.Name, iface.Index, mtu, nil)
	}
	if err = prepare(1400); err == nil {
		t.Fatal("accepted mismatched ingress")
	}
	send(40101)
	if err = prepare(1500); err != nil {
		t.Fatal(err)
	}
	send(40102)
	if err = l.CommitPreparedSwitch(); err != nil {
		t.Fatal(err)
	}
	if err = l.RetireCommittedSwitch(); err != nil {
		t.Fatal(err)
	}
	send(40103)
	relayed(t, dst)
	if opens != 1 {
		t.Fatalf("TUN opened %d times", opens)
	}
}
