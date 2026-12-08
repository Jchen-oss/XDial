package main

import "C"
import (
	"fmt"
	"github.com/miekg/dns"

	"time"
)

//export xd_timing
func xd_timing() *C.char {
	name := fmt.Sprintf("xdprobe-%d.badssl.com.", time.Now().UnixNano())
	q := new(dns.Msg)
	q.SetQuestion(name, dns.TypeA)
	client := dns.Client{Net: "udp4", Timeout: 5 * time.Second}
	reply, rtt, probeErr := client.Exchange(q, "198.18.0.2:53")
	trace := fmt.Sprintf("q=%s id=%d tun_reply=%v", name, q.Id, probeErr)
	if reply != nil {
		trace += fmt.Sprintf(" rcode=%d answers=%v time=%s", reply.Rcode, reply.Answer, rtt)
	}
	return cstr(trace)
}
