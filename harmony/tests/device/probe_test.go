//go:build harmony

package main

import (
	"crypto/tls"
	"crypto/x509"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/kafeifei/xdial/core/libbox"
	"github.com/miekg/dns"
)

func TestDirect(t *testing.T) {
	web := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200) }))
	defer web.Close()
	roots := x509.NewCertPool()
	roots.AddCert(web.Certificate())
	socket, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	resolver := &dns.Server{PacketConn: socket, Handler: dns.HandlerFunc(func(w dns.ResponseWriter, r *dns.Msg) {
		m := new(dns.Msg).SetReply(r)
		m.Answer = []dns.RR{&dns.A{Hdr: dns.RR_Header{Name: r.Question[0].Name, Rrtype: dns.TypeA, Class: dns.ClassINET}, A: net.IPv4(127, 0, 0, 1)}}
		w.WriteMsg(m)
	})}
	go resolver.ActivateAndServe()
	defer resolver.Shutdown()
	core := libbox.New(nil)
	defer core.Stop()
	ifaces, err := net.Interfaces()
	if err != nil {
		t.Fatal(err)
	}
	for _, iface := range ifaces {
		if iface.Flags&net.FlagLoopback != 0 {
			core.SetDefaultInterface(iface.Name, iface.Index)
			break
		}
	}
	if err := verify(core, socket.LocalAddr().String(), "example.com", web.Listener.Addr().(*net.TCPAddr).Port, &tls.Config{RootCAs: roots}); err != nil {
		t.Fatal(err)
	}
}
