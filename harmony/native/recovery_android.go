//go:build harmony && arm64

package main

// #include <stdlib.h>
import "C"

import (
	"encoding/json"
	"errors"
	"time"

	"github.com/kafeifei/xdial/core/libbox"
	"github.com/kafeifei/xdial/core/recovery"
)

// All calls, including release, are serialized by registry. The original TUN
// remains owned by VpnConnection across successive sing-box generations.
var links = make(map[uint32]snapshot)
var runs = make(map[uint32]*vpnRun)
var origin = time.Now()

func monotonicMS() int64 { return time.Since(origin).Milliseconds() }

func (s snapshot) identity() string {
	if s.NetID <= 0 || s.Index == 0 || len(s.Facts.Addresses) == 0 || len(s.DNS) == 0 {
		return ""
	}
	// A capability change alone must not replace a healthy session.
	s.Validated = false
	data, _ := json.Marshal(s)
	return string(data)
}

type vpnRun struct {
	egress    string
	probeID   uint64
	intent    *recovery.ConnectionController
	request   preparation
	initial   session
	identity  string
	validated bool
	fd        int
}

func newRun(p preparation, s session, link snapshot) *vpnRun {
	r := &vpnRun{intent: recovery.NewConnectionController(), request: p, initial: s, identity: link.identity(), validated: link.Validated}
	r.intent.RequestConnection(true)
	r.intent.ObserveUnderlay(r.identity)
	return r
}

func (r *vpnRun) reconcile(link snapshot, now func() int64, stop func() error, start func(preparation, session) error) error {
	key := link.identity()
	if key != r.identity {
		r.probeID++
		r.egress = ""
		if r.request.StopOnNetworkChange {
			r.intent.RequestConnection(false)
			if err := stop(); err != nil {
				return err
			}
			return errors.New("network changed with reconnect disabled")
		}
		r.intent.ObserveUnderlay(key)
		r.initial = session{}
		if err := stop(); err != nil {
			return errors.New("cannot retire VPN session")
		}
		r.identity = key
	} else if link.Validated && !r.validated {
		r.intent.NetworkBecameReachable()
	}
	r.validated = link.Validated
	epoch := r.intent.NextAttempt(now())
	if epoch == 0 {
		return nil
	}
	r.probeID++
	r.egress = ""
	r.request.NetID, r.request.DNS = link.NetID, link.DNS
	prepared := r.initial
	r.initial = session{}
	err := start(r.request, prepared)
	retry := recovery.IsTransient(err)
	r.intent.CompleteAttempt(epoch, err == nil, retry, now())
	if err != nil {
		if stopErr := stop(); stopErr != nil || !retry {
			return errors.New("VPN session failed")
		}
	}
	return nil
}

func (r *vpnRun) drive(core *libbox.Libbox, link snapshot) error {
	return r.reconcile(link, monotonicMS, core.Stop, func(p preparation, s session) error {
		if s.compiled == "" {
			var err error
			s, err = prepare(core, p)
			if err != nil {
				return err
			}
		}
		if err := core.SetStablePacketIngress(true); err != nil {
			return err
		}
		core.SetTunFD(r.fd)
		core.SetTunOpener(systemTunnel(r.fd))
		return core.StartAndroidSession(s.profile, s.compiled, nil)
	})
}

//export XDialRecover
func XDialRecover(handle C.uint, status **C.char) *C.char {
	registry.Lock()
	defer registry.Unlock()
	id := uint32(handle)
	r := runs[id]
	if r == nil || r.fd <= 0 || status == nil {
		return result(errors.New("invalid active VPN handle"))
	}
	if err := r.drive(registry.cores[id], links[id]); err != nil {
		return result(err)
	}
	data, _ := json.Marshal(struct {
		State     json.RawMessage `json:"state"`
		Scenarios scenarioView    `json:"scenarios"`
		Delay     int64           `json:"delay"`
	}{json.RawMessage(r.intent.Snapshot()), scenarioSummary(r.request.Profile), r.intent.RetryAfter(monotonicMS())})
	*status = C.CString(string(data))
	return nil
}
