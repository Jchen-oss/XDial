//go:build harmony && arm64

package main

import (
	"encoding/json"
	"errors"
	"os"
	"syscall"
	"testing"

	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

func TestTunnelMTU(t *testing.T) {
	const source = `{"inbounds":[{"type":"tun","mtu":4064,"stack":"gvisor"},{"type":"socks","listen_port":1234}],"route":{"value":9007199254740993}}`
	got, err := tunnelMTU(source, 1500)
	if err != nil {
		t.Fatal(err)
	}
	var root map[string]json.RawMessage
	if err = json.Unmarshal([]byte(got), &root); err != nil {
		t.Fatal(err)
	}
	if string(root["route"]) != `{"value":9007199254740993}` || string(root["inbounds"]) != `[{"mtu":1500,"stack":"gvisor","type":"tun"},{"listen_port":1234,"type":"socks"}]` {
		t.Fatal(got)
	}
	for _, invalid := range []string{`{}`, `{"inbounds":[{"type":"socks"}]}`, `{"inbounds":[{"type":"tun"},{"type":"tun"}]}`} {
		if _, err := tunnelMTU(invalid, 1500); err == nil {
			t.Fatalf("accepted %s", invalid)
		}
	}
}

func TestSystemTunnelDoesNotConsumeBorrowedFD(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	for _, fd := range []int{-1, int(r.Fd())} {
		options := tun.Options{MTU: 1500}
		dev, err := systemTunnel(fd)(&options, option.TunPlatformOptions{})
		if err == nil || dev != nil {
			t.Fatal("unexpected TUN")
		}
		if options.FileDescriptor != 0 {
			if _, err = unix.FcntlInt(uintptr(options.FileDescriptor), unix.F_GETFD, 0); !errors.Is(err, syscall.EBADF) {
				t.Fatal("duplicate leaked")
			}
		}
	}
	if _, err = r.Stat(); err != nil {
		t.Fatal(err)
	}
}
