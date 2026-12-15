//go:build harmony

package main

import (
	"context"
	"crypto/tls"
	"fmt"
	"net"
	"net/http"
	"time"

	"github.com/kafeifei/xdial/core/libbox"
	"github.com/miekg/dns"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/protocol/socks"
)

// Route both a DNS datagram and a verified HTTPS request through the same
// Direct outbound. Never let the host resolver take over on failure.
func verify(core *libbox.Libbox, server, host string, port int, roots *tls.Config) error {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	proxy := l.Addr().(*net.TCPAddr)
	if err = l.Close(); err != nil {
		return err
	}
	config := fmt.Sprintf(`{"log":{"disabled":true},"inbounds":[{"type":"socks","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}}`, proxy.Port)
	if err = core.StartStandalone(config); err != nil {
		return fmt.Errorf("start Direct: %w", err)
	}
	client := socks.NewClient(N.SystemDialer, M.ParseSocksaddr(proxy.String()), socks.Version5, "", "")
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	conn, err := client.DialContext(ctx, "udp", M.ParseSocksaddr(server))
	if err != nil {
		return fmt.Errorf("UDP: %w", err)
	}
	defer conn.Close()
	deadline, _ := ctx.Deadline()
	if err = conn.SetDeadline(deadline); err != nil {
		return err
	}
	q := new(dns.Msg).SetQuestion(dns.Fqdn(host), dns.TypeA)
	wire, err := q.Pack()
	if err != nil {
		return err
	}
	if _, err = conn.Write(wire); err != nil {
		return fmt.Errorf("DNS write: %w", err)
	}
	buf := make([]byte, 4096)
	n, err := conn.Read(buf)
	if err != nil {
		return fmt.Errorf("DNS read: %w", err)
	}
	var reply dns.Msg
	if err = reply.Unpack(buf[:n]); err != nil || reply.Id != q.Id || !reply.Response || reply.Rcode != dns.RcodeSuccess {
		return fmt.Errorf("invalid DNS response")
	}
	for _, rr := range reply.Answer {
		a, ok := rr.(*dns.A)
		if !ok {
			continue
		}
		dst := M.ParseSocksaddrHostPort(a.A.String(), uint16(port))
		tr := &http.Transport{TLSClientConfig: roots, DisableKeepAlives: true, DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return client.DialContext(ctx, "tcp", dst)
		}}
		req, err := http.NewRequestWithContext(ctx, "GET", "https://"+host+"/", nil)
		if err != nil {
			return err
		}
		res, err := tr.RoundTrip(req)
		if err != nil {
			return fmt.Errorf("DNS/UDP OK, TCP/HTTPS: %w", err)
		}
		res.Body.Close()
		if res.StatusCode != http.StatusOK {
			return fmt.Errorf("HTTPS %d", res.StatusCode)
		}
		return nil
	}
	return fmt.Errorf("no A record")
}
