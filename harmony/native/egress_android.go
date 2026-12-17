//go:build harmony && arm64

package main

import "C"

import (
	"encoding/json"
	"sync"
	"time"

	"github.com/kafeifei/xdial/core/config"
)

const maxEgressProbeLines = 8

type egressProbeTarget struct {
	tag  string
	kind config.LineType
}

type egressProbeReading struct {
	Kind      config.LineType `json:"kind"`
	Address   string          `json:"address,omitempty"`
	ElapsedMS int64           `json:"elapsed_ms"`
}

func egressProbeTargets(profile *config.Profile) ([]egressProbeTarget, error) {
	plan, err := config.BuildConnectionPlan(profile)
	if err != nil {
		return nil, err
	}
	seen := make(map[string]bool)
	var targets []egressProbeTarget
	for _, task := range plan.Tasks {
		if task.Kind != config.ConnectionTaskLine {
			continue
		}
		var tag string
		switch config.LineType(task.ResourceType) {
		case config.LineTypeDirect:
			tag = "direct"
		case config.LineTypeVPN:
			tag = "vpn"
		case config.LineTypeShadowsocks:
			tag, _ = config.LineOutbound(profile.FindLine(task.ResourceID))["tag"].(string)
		}
		if tag != "" && !seen[tag] {
			seen[tag] = true
			targets = append(targets, egressProbeTarget{tag: tag, kind: config.LineType(task.ResourceType)})
		}
	}
	return targets, nil
}

// Start once per explicit user request. Polling never starts network traffic.
// The core owns probe leases. Do not hold the registry lock during network I/O.
//
//export XDialEgress
func XDialEgress(handle C.uint, start C.int) *C.char {
	registry.Lock()
	defer registry.Unlock()
	id := uint32(handle)
	r, c := runs[id], registry.cores[id]
	if r == nil || c == nil || r.fd <= 0 {
		return nil
	}
	if start == 0 {
		return C.CString(r.egress)
	}
	if r.egress == "pending" {
		return C.CString(r.egress)
	}
	profile, err := config.ParseProfile([]byte(r.request.Profile))
	if err != nil {
		return nil
	}
	targets, err := egressProbeTargets(profile)
	if err != nil || len(targets) == 0 {
		return nil
	}
	r.egress = "pending"
	r.probeID++
	token := r.probeID
	go func() {
		total := len(targets)
		targets = targets[:min(total, maxEgressProbeLines)]
		readings := make([]egressProbeReading, len(targets))
		var workers sync.WaitGroup
		for i, target := range targets {
			workers.Go(func() {
				start := time.Now()
				address, err := c.ProbeOutboundIP(target.tag, 6000)
				if err != nil {
					address = ""
				}
				// The shared probe validates a public IP and uses fixed HTTPS endpoints.
				// Never expose its raw network errors, tags or profile fields to the UI.
				readings[i] = egressProbeReading{Kind: target.kind, Address: address, ElapsedMS: time.Since(start).Milliseconds()}
			})
		}
		workers.Wait()
		data, _ := json.Marshal(map[string]any{"readings": readings, "omitted": total - len(targets)})

		registry.Lock()
		defer registry.Unlock()
		if runs[id] == r && token == r.probeID {
			r.egress = string(data)
		}
	}()
	return C.CString("pending")
}
