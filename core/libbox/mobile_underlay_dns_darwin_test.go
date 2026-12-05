//go:build darwin && cgo

package libbox

import (
	"context"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"net"
	"testing"
	"time"

	boxDNS "github.com/sagernet/sing-box/dns"

	mDNS "github.com/miekg/dns"
)

func TestUnpackUnderlayDNSRecords(t *testing.T) {
	// Two callback frames (CNAME and HTTPS) can have different owners and TTLs.
	const alias = "alias.example."
	const target = "service.example."
	cnameRdata, err := hex.DecodeString("0773657276696365076578616d706c6500")
	if err != nil {
		t.Fatal(err)
	}
	httpsRdata, err := hex.DecodeString("00010000010003026832")
	if err != nil {
		t.Fatal(err)
	}
	var framed []byte
	for _, record := range []struct {
		owner  string
		rrType uint16
		ttl    uint32
		rdata  []byte
	}{
		{alias, mDNS.TypeCNAME, 20, cnameRdata},
		{target, mDNS.TypeHTTPS, 90, httpsRdata},
	} {
		framed = binary.BigEndian.AppendUint16(framed, uint16(len(record.owner)))
		framed = binary.BigEndian.AppendUint16(framed, record.rrType)
		framed = binary.BigEndian.AppendUint16(framed, mDNS.ClassINET)
		framed = binary.BigEndian.AppendUint16(framed, uint16(len(record.rdata)))
		framed = binary.BigEndian.AppendUint32(framed, record.ttl)
		framed = append(framed, record.owner...)
		framed = append(framed, record.rdata...)
	}

	records, err := unpackUnderlayDNSRecords(framed)
	if err != nil {
		t.Fatal(err)
	}
	if len(records) != 2 ||
		records[0].String() != "alias.example.\t20\tIN\tCNAME\tservice.example." ||
		records[1].String() != "service.example.\t90\tIN\tHTTPS\t1 . alpn=\"h2\"" {
		t.Fatalf("decoded unexpected records: %v", records)
	}
	if _, err := unpackUnderlayDNSRecords(framed[:len(framed)-1]); err == nil {
		t.Fatal("accepted a truncated record")
	}
}

func TestMobileUnderlayDNSDarwinNegativeLookupReturnsPromptly(t *testing.T) {
	loopback, err := net.InterfaceByName("lo0")
	if err != nil {
		t.Fatalf("resolve lo0 interface: %v", err)
	}
	for _, qtype := range []uint16{mDNS.TypeAAAA, mDNS.TypeA} {
		t.Run(mDNS.TypeToString[qtype], func(t *testing.T) {
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			start := time.Now()
			_, lookupErr := darwinScopedDNSServiceLookup(
				ctx,
				loopback.Index,
				mDNS.Question{
					Name:   "nonexistent.invalid.",
					Qtype:  qtype,
					Qclass: mDNS.ClassINET,
				},
				2*time.Second,
			)
			elapsed := time.Since(start)
			var rcodeErr boxDNS.RcodeError
			isNegative := errors.Is(lookupErr, errMobileUnderlayDNSNoData) ||
				(errors.As(lookupErr, &rcodeErr) && int(rcodeErr) == mDNS.RcodeNameError)
			if !isNegative {
				t.Fatalf("negative lookup returned err=%v after %v, want immediate negative result (not timeout)", lookupErr, elapsed)
			}
			if elapsed >= time.Second {
				t.Fatalf("negative lookup took %v, expected immediate return (<1s)", elapsed)
			}
		})
	}
}
