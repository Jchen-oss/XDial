// Package main is a HarmonyOS feasibility spike: a flat C ABI over core/libbox,
// built as a c-shared library with the OHOS NDK. It mirrors the Android
// TunnelService call sequence and adds no routing logic of its own.
//
// Every call takes and returns plain C strings (JSON where structured). Returned
// strings are allocated with malloc and must be released with xd_free.
package main

/*
#include <stdlib.h>
typedef int (*xd_protect_fn)(int fd);
static int xd_call_protect(xd_protect_fn fn, int fd) { return fn(fd); }
*/
import "C"

import (
	"encoding/json"
	"errors"
	"net"
	"os"
	"runtime"
	"sync"
	"sync/atomic"
	"unsafe"

	"github.com/kafeifei/xdial/core/libbox"
)

var (
	mu       sync.Mutex
	core     *session
	lastErr  atomic.Value
	protects atomic.Int64
	failures atomic.Int64
)

type callback struct{}

func (callback) OnStatusChanged(string) {}
func (callback) OnError(code int, message string) {
	lastErr.Store(map[string]any{"code": code, "message": message})
}

type session struct {
	*libbox.Libbox
	protector protector
}

type protector struct{ bind C.xd_protect_fn }

var errMissingBinding = errors.New("ohos: socket binding callback not registered")

func (p protector) ProtectSocket(fd int) error {
	if p.bind == nil {
		failures.Add(1)
		return errMissingBinding
	}
	if C.xd_call_protect(p.bind, C.int(fd)) != 0 {
		failures.Add(1)
		return errors.New("ohos: socket protection denied")
	}
	protects.Add(1)
	return nil
}

func cstr(s string) *C.char { return C.CString(s) }

func result(value string, err error) *C.char {
	out := map[string]any{"ok": err == nil, "value": value}
	if err != nil {
		out["message"] = err.Error()
	}
	b, _ := json.Marshal(out)
	return cstr(string(b))
}

func startup(r *libbox.StartupResult) *C.char {
	b, _ := json.Marshal(map[string]any{"ok": r.Message == "", "value": r.Value, "message": r.Message, "retryable": r.Retryable})
	return cstr(string(b))
}

func current() (*session, error) {
	mu.Lock()
	defer mu.Unlock()
	if core == nil {
		return nil, errors.New("ohos: core not created")
	}
	return core, nil
}

//export xd_free
func xd_free(p *C.char) { C.free(unsafe.Pointer(p)) }

// xd_setenv exists because musl does not hand envp to c-shared init, so the Go
// runtime starts with an empty environment. Spike use: SSL_CERT_FILE / SSL_CERT_DIR.
//
//export xd_setenv
func xd_setenv(key, value *C.char) *C.char {
	return result("", os.Setenv(C.GoString(key), C.GoString(value)))
}

//export xd_create_bound
func xd_create_bound(fn C.xd_protect_fn) *C.char {
	if fn == nil {
		return result("", errMissingBinding)
	}
	return createCore(protector{bind: fn})
}

// xd_create is the standalone configuration harness entry point.
//
//export xd_create
func xd_create() *C.char { return createCore(protector{}) }

func createCore(p protector) *C.char {
	mu.Lock()
	defer mu.Unlock()
	if core != nil {
		return result("", errors.New("ohos: core already created"))
	}
	c := libbox.New(callback{})
	if err := c.SetSocketProtector(p); err != nil {
		return result("", err)
	}
	core = &session{Libbox: c, protector: p}
	return result("created", nil)
}

//export xd_set_network
func xd_set_network(interfacesJSON *C.char, defaultName *C.char, defaultIndex C.int) *C.char {
	c, err := current()
	if err != nil {
		return result("", err)
	}
	if err := c.SetNetworkInterfaces(C.GoString(interfacesJSON)); err != nil {
		return result("", err)
	}
	c.SetDefaultInterface(C.GoString(defaultName), int(defaultIndex))
	return result("", nil)
}

//export xd_prepare_config
func xd_prepare_config(profileJSON, systemDNSJSON, basePath *C.char) *C.char {
	c, err := current()
	if err != nil {
		return result("", err)
	}
	value, perr := c.PrepareAndroidConfig(C.GoString(profileJSON), C.GoString(systemDNSJSON), C.GoString(basePath))
	out := map[string]any{"ok": perr == nil, "value": value}
	if perr != nil {
		// Spike-only: expose the unwrapped cause chain for on-device debugging.
		var chain []string
		for e := perr; e != nil; e = errors.Unwrap(e) {
			chain = append(chain, e.Error())
		}
		out["message"] = perr.Error()
		out["debug_chain"] = chain
	}
	b, _ := json.Marshal(out)
	return cstr(string(b))
}

//export xd_start
func xd_start(tunFD C.int, profileJSON, configJSON, systemDNSJSON *C.char) *C.char {
	c, err := current()
	if err != nil {
		return result("", err)
	}
	if c.protector.bind == nil {
		return result("", errMissingBinding)
	}
	if err := c.SetStablePacketIngress(true); err != nil {
		return result("", err)
	}
	c.SetTunFD(int(tunFD))
	return startup(c.StartAndroidSessionResult(C.GoString(profileJSON), C.GoString(configJSON), C.GoString(systemDNSJSON)))
}

//export xd_prepare_switch
func xd_prepare_switch(profile, snapshot, path *C.char) *C.char {
	c, err := current()
	if err != nil {
		return result("", err)
	}
	var f struct {
		DNS        []string
		Interfaces string
		Name       string
		Index      int
	}
	if err = json.Unmarshal([]byte(C.GoString(snapshot)), &f); err != nil {
		return result("", err)
	}
	dns, err := json.Marshal(f.DNS)
	if err != nil {
		return result("", err)
	}
	candidate := C.GoString(profile)
	if err = c.PrepareAndroidSwitch(candidate, string(dns), C.GoString(path), f.Interfaces, f.Name, f.Index); err != nil {
		return result("", err)
	}
	ready, err := c.AndroidPreparedSwitchReady(candidate)
	if err != nil || !ready {
		c.AbortPreparedSwitch()
		if err == nil {
			err = errors.New("candidate is not ready")
		}
		return result("", err)
	}
	return result("", nil)
}

//export xd_finish_switch
func xd_finish_switch(action *C.char) *C.char {
	c, err := current()
	if err != nil {
		return result("", err)
	}
	if C.GoString(action) == "abort" {
		return result("", c.AbortPreparedSwitch())
	}
	if err := c.CommitPreparedSwitch(); err != nil {
		c.AbortPreparedSwitch()
		return result("", err)
	}
	return result("", c.RetireCommittedSwitch())
}

//export xd_stop
func xd_stop() *C.char {
	mu.Lock()
	c := core
	core = nil
	mu.Unlock()
	if c == nil {
		return result("", nil)
	}
	return result("", c.Stop())
}

// xd_interfaces reports what Go's netlink-based interface listing sees in this
// sandbox (spike diagnostics for the interface index source).
//
//export xd_interfaces
func xd_interfaces() *C.char {
	ifs, err := net.Interfaces()
	type item struct {
		Name  string `json:"name"`
		Index int    `json:"index"`
		MTU   int    `json:"mtu"`
	}
	var list []item
	for _, i := range ifs {
		list = append(list, item{i.Name, i.Index, i.MTU})
	}
	out := map[string]any{"ok": err == nil, "value": list}
	if err != nil {
		out["message"] = err.Error()
	}
	b, _ := json.Marshal(out)
	return cstr(string(b))
}

// xd_stack dumps all goroutines (spike diagnostics for hangs).
//
//export xd_stack
func xd_stack() *C.char {
	buf := make([]byte, 1<<20)
	n := runtime.Stack(buf, true)
	return cstr(string(buf[:n]))
}

//export xd_diagnostics
func xd_diagnostics() *C.char {
	out := map[string]any{"protected_sockets": protects.Load(), "protection_failures": failures.Load()}
	if v := lastErr.Load(); v != nil {
		out["last_error"] = v
	}
	if c, err := current(); err == nil {
		out["core"] = c.Diagnostics()
	}
	b, _ := json.Marshal(out)
	return cstr(string(b))
}

// xd_traffic returns the running core's cumulative byte counters, or "" when no
// core exists in this process. Only totals cross the bridge, never destinations.
//
//export xd_traffic
func xd_traffic() *C.char {
	c, err := current()
	if err != nil {
		return cstr("")
	}
	return cstr(c.TrafficTotals())
}

func main() {}
