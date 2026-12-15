//go:build harmony && arm64

package main

/*
#include <errno.h>
#ifdef __OHOS__
#include <network/netmanager/net_connection.h>
static int bindSocket(int fd, int netID) {
    // BindSocket may accept a stale ID. Never silently move a session to a
    // different network while its DNS and interface facts still refer to this one.
    NetConn_NetHandle network = {0};
    int rc = OH_NetConn_GetDefaultNet(&network);
    if (rc != 0) return rc;
    if (network.netId != netID) return ENETUNREACH;
    return OH_NetConn_BindSocket(fd, &network);
}
#else
static int bindSocket(int fd, int netID) { return ENOTSUP; }
#endif
*/
import "C"

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"runtime"
	"syscall"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/libbox"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

// protectProcessNet excludes the extension. Pin each dial to the OS network
// captured before VPN creation, including DNS sockets. Never retry unbound.
type underlay int32

func (n underlay) ProtectSocket(fd int) error {
	if rc := C.bindSocket(C.int(fd), C.int(n)); rc != 0 {
		return fmt.Errorf("underlay bind failed (%d)", int(rc))
	}
	return nil
}

type preparation struct {
	Profile string   `json:"profile"`
	DNS     []string `json:"dns"`
	NetID   underlay `json:"netId"`
	MTU     int      `json:"mtu"`
	Base    string   `json:"base"`
}

type session struct{ profile, compiled string }

// Guarded by registry. Only the handle that prepared a session can start it.
var pending = make(map[uint32]session)

// Override only the system-owned TUN parameter, preserving all other compiler
// output (including integer values) and the shared generator's platform defaults.
func tunnelMTU(data string, mtu int) (string, error) {
	var root map[string]json.RawMessage
	if err := json.Unmarshal([]byte(data), &root); err != nil {
		return "", err
	}
	var inbounds []map[string]json.RawMessage
	if err := json.Unmarshal(root["inbounds"], &inbounds); err != nil {
		return "", err
	}
	count := 0
	for _, in := range inbounds {
		if string(in["type"]) == `"tun"` {
			in["mtu"], _ = json.Marshal(mtu)
			count++
		}
	}
	if count != 1 {
		return "", errors.New("expected one TUN")
	}
	root["inbounds"], _ = json.Marshal(inbounds)
	out, err := json.Marshal(root)
	return string(out), err
}

// Limit the acceptance build to offline manual rules. Only the shared
// compiler decides which lines are active and how DNS and traffic are routed.
func validateAcceptanceProfile(raw string) error {
	profile, err := config.ParseProfile([]byte(raw))
	if err != nil || config.ValidateDocumentProfile(profile) != nil {
		return errors.New("invalid acceptance profile")
	}
	for _, line := range profile.Lines {
		switch line.Type {
		case config.LineTypeDirect:
		case config.LineTypeShadowsocks:
			if line.SSServer == "" || line.SSPort < 1 || line.SSPort > 65535 || line.SSMethod == "" || line.SSPass == "" {
				return errors.New("incomplete Shadowsocks line")
			}
		default:
			return errors.New("unsupported acceptance line")
		}
	}
	for _, rule := range profile.RuleSets {
		if rule.Type != config.RuleSetTypeManual {
			return errors.New("expected manual acceptance rules")
		}
	}
	if _, err = config.BuildConnectionPlan(profile); err != nil {
		return errors.New("invalid connection plan")
	}
	return nil
}

func prepare(core *libbox.Libbox, p preparation) (session, error) {
	if p.NetID <= 0 || p.MTU < 1280 || p.MTU > 65535 || p.Base == "" || len(p.DNS) == 0 {
		return session{}, errors.New("invalid VPN parameters")
	}
	if err := validateAcceptanceProfile(p.Profile); err != nil {
		return session{}, err
	}
	// The OHOS app process has no inherited SSL_CERT_DIR. Use the system roots
	// for TLS (including the compiler-selected DoH transport).
	if runtime.GOOS == "android" {
		if err := os.Setenv("SSL_CERT_DIR", "/etc/security/certificates"); err != nil {
			return session{}, err
		}
	}
	if err := core.SetSocketProtector(p.NetID); err != nil {
		return session{}, err
	}
	dns, _ := json.Marshal(p.DNS)
	compiled, err := core.PrepareAndroidConfig(p.Profile, string(dns), p.Base, nil)
	if err != nil {
		return session{}, errors.New("VPN configuration preparation failed")
	}
	compiled, err = tunnelMTU(compiled, p.MTU)
	if err != nil {
		return session{}, err
	}
	// Detect a denied binding before redirecting system traffic.
	fd, err := syscall.Socket(syscall.AF_INET, syscall.SOCK_DGRAM, 0)
	if err != nil {
		return session{}, err
	}
	defer syscall.Close(fd)
	if err = p.NetID.ProtectSocket(fd); err != nil {
		return session{}, err
	}
	return session{p.Profile, compiled}, nil
}

//export XDialPrepare
func XDialPrepare(handle C.uint, raw *C.char) *C.char {
	registry.Lock()
	defer registry.Unlock()
	id := uint32(handle)
	core := registry.cores[id]
	if core == nil || raw == nil {
		return result(errors.New("invalid VPN handle or request"))
	}
	if _, ok := pending[id]; ok {
		return result(errors.New("already prepared"))
	}
	var p preparation
	if err := json.Unmarshal([]byte(C.GoString(raw)), &p); err != nil {
		return result(errors.New("invalid VPN request"))
	}
	s, err := prepare(core, p)
	if err == nil {
		pending[id] = s
	}
	return result(err)
}

// Only VpnConnection.create hands us this packet device. The sandbox denies
// TUNGETIFF on a working system TUN. Never register a guessed interface name.
func systemTunnel(fd int) libbox.TunOpener {
	return func(options *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
		dup, err := unix.FcntlInt(uintptr(fd), unix.F_DUPFD_CLOEXEC, 3)
		if err != nil {
			return nil, err
		}
		options.FileDescriptor = dup
		options.KnownPacketDevice = true
		options.Name = ""
		options.EXP_ExternalConfiguration = true
		device, err := tun.New(*options)
		if err != nil {
			unix.Close(dup)
			return nil, err
		}
		name, err := device.Name()
		if err != nil && !errors.Is(err, syscall.EACCES) {
			device.Close()
			return nil, err
		}
		if name != "" {
			options.Name = name
			if options.InterfaceMonitor != nil {
				options.InterfaceMonitor.RegisterMyInterface(name)
			}
		}
		return device, nil
	}
}

//export XDialStart
func XDialStart(handle C.uint, fd C.int) *C.char {
	registry.Lock()
	defer registry.Unlock()
	id := uint32(handle)
	core := registry.cores[id]
	s, ok := pending[id]
	if core == nil || !ok || fd <= 0 {
		return result(errors.New("invalid prepared session or TUN"))
	}
	delete(pending, id)
	// Libbox duplicates this borrowed fd. The VPN extension owns the original.
	core.SetTunFD(int(fd))
	core.SetTunOpener(systemTunnel(int(fd)))
	if err := core.StartAndroidSession(s.profile, s.compiled, nil); err != nil {
		return result(errors.New("VPN session start failed"))
	}
	return nil
}

//export XDialTraffic
func XDialTraffic(handle C.uint) *C.char {
	registry.Lock()
	defer registry.Unlock()
	if core := registry.cores[uint32(handle)]; core != nil {
		return C.CString(core.TrafficTotals())
	}
	return nil
}
