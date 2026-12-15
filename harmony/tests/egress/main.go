//go:build harmony

// Local acceptance fixture. No general-purpose proxy: the relay can reach only
// the test listener and the shared compiler's fixed DoH endpoint.
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/signal"
	"syscall"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter/certificate"
	"github.com/sagernet/sing-box/adapter/endpoint"
	"github.com/sagernet/sing-box/adapter/inbound"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/adapter/service"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/dns/transport/local"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/direct"
	"github.com/sagernet/sing-box/protocol/shadowsocks"
	jsonext "github.com/sagernet/sing/common/json"
)

func check(err error) {
	if err != nil {
		log.Fatal(err)
	}
}

func main() {
	if len(os.Args) != 3 {
		log.Fatal("usage: egress <LAN IPv4> <new private profile path>")
	}
	host, err := netip.ParseAddr(os.Args[1])
	check(err)
	if !host.Is4() || !host.IsPrivate() {
		log.Fatal("expected a private IPv4 address")
	}
	key := make([]byte, 32)
	_, err = rand.Read(key)
	check(err)
	password := hex.EncodeToString(key)
	ins := inbound.NewRegistry()
	shadowsocks.RegisterInbound(ins)
	outs := outbound.NewRegistry()
	direct.RegisterOutbound(outs)
	resolvers := dns.NewTransportRegistry()
	local.RegisterTransport(resolvers)
	ctx := box.Context(context.Background(), ins, outs, endpoint.NewRegistry(), resolvers, service.NewRegistry(), certificate.NewRegistry())
	raw := fmt.Sprintf(`{
 "log":{"level":"info"},
 "inbounds":[{"type":"shadowsocks","listen":"%s","listen_port":18085,"method":"aes-128-gcm","password":"%s"}],
 "outbounds":[{"type":"direct","tag":"fixture"}],
 "route":{"rules":[
 {"ip_cidr":"192.0.2.6/32","port":18086,"action":"route","outbound":"fixture","override_address":"%s"},
 {"ip_cidr":"1.1.1.1/32","port":443,"network":"tcp","action":"route","outbound":"fixture"},
 {"action":"reject"}]}}`, host, password, host)
	options, err := jsonext.UnmarshalExtendedContext[option.Options](ctx, []byte(raw))
	check(err)
	relay, err := box.New(box.Options{Options: options, Context: ctx})
	check(err)
	check(relay.Start())
	defer relay.Close()
	addr := net.JoinHostPort(host.String(), "18086")
	tcp, err := net.Listen("tcp4", addr)
	check(err)
	defer tcp.Close()
	udp, err := net.ListenPacket("udp4", addr)
	check(err)
	defer udp.Close()
	go serveUDP(udp)
	server := http.Server{ReadHeaderTimeout: 5 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/probe" {
			http.NotFound(w, r)
			return
		}
		log.Printf("TCP host=%s peer=%s", r.Host, r.RemoteAddr)
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Connection", "close")
		w.Header().Set("Content-Type", "text/html")
		fmt.Fprintf(w, page, host)
	})}
	go func() { log.Print(server.Serve(tcp)) }()
	f, err := os.OpenFile(os.Args[2], os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	check(err)
	defer os.Remove(os.Args[2])
	profile := fmt.Sprintf(`{"lines":[{"id":"direct","type":"direct","enabled":true},{"id":"ss","type":"shadowsocks","enabled":true,"ss_server":"%s","ss_port":18085,"ss_password":"%s","ss_method":"aes-128-gcm"}],
 "rule_sets":[{"id":"host","type":"manual","enabled":true,"domains":["example.net"]},{"id":"ip","type":"manual","enabled":true,"cidrs":["192.0.2.6/32"]}],
 "scenarios":[{"id":"split","default_line_id":"direct","bindings":[{"rule_set_id":"host","line_id":"ss"},{"rule_set_id":"ip","line_id":"ss"}]}],"active_scenario_id":"split"}`, host, password)
	check(json.NewEncoder(f).Encode(json.RawMessage(profile)))
	check(f.Close())
	log.Print("ready; expires in 15 minutes")
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	select {
	case <-ctx.Done():
	case <-time.After(15 * time.Minute):
	}
}

func serveUDP(c net.PacketConn) {
	b := make([]byte, 2048)
	for {
		n, peer, err := c.ReadFrom(b)
		if err != nil {
			return
		}
		if n >= 20 && string(b[:2]) == "\x00\x01" && string(b[4:8]) == "\x21\x12\xa4\x42" {
			log.Printf("UDP STUN peer=%s transaction=%x", peer, b[8:20])
			// RFC 5389 binding success with XOR-MAPPED-ADDRESS.
			a := peer.(*net.UDPAddr)
			reply := append([]byte{1, 1, 0, 12}, b[4:20]...)
			reply = append(reply, 0, 32, 0, 8, 0, 1, byte(a.Port>>8)^0x21, byte(a.Port)^0x12)
			for i, v := range a.IP.To4() {
				reply = append(reply, v^b[4+i])
			}
			c.WriteTo(reply, peer)
		}
	}
}

const page = `<!doctype html><meta name="viewport" content="width=device-width"><h2>XDial TCP</h2><pre id="out"></pre><script>
const peers=[];
for(const ip of ["%s","192.0.2.6"]){
 const pc=new RTCPeerConnection({iceServers:[{urls:"stun:"+ip+":18086"}]});
 peers.push(pc);pc.createDataChannel("probe");
 pc.onicecandidate=e=>{if(e.candidate && e.candidate.type==="srflx")document.querySelector("#out").textContent+="UDP "+ip+" OK\n"};
 pc.createOffer().then(o=>pc.setLocalDescription(o));
 setTimeout(()=>pc.close(),10000);
}
</script>`
