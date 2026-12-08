package main

import "C"

import (
	"errors"
	"os"
	"strconv"
	"syscall"
	"time"

	"github.com/kafeifei/xdial/core/recovery"
)

// The UI process survives a VPN extension reclaim. The bridge serializes these
// calls. Only an acknowledged session whose owner has exited may be relaunched.
var supervisor struct {
	owner      string
	controller *recovery.ConnectionController
	lease      int64
}
var clockStart = time.Now()

//export xd_recovery_attempt
func xd_recovery_attempt(ownerFile, underlay *C.char) *C.char {
	path := C.GoString(ownerFile)
	data, err := os.ReadFile(path)
	if err != nil {
		return cstr("")
	}
	pid, err := strconv.Atoi(string(data))
	if err != nil || pid <= 0 {
		return cstr("")
	}
	owner := path + ":" + string(data)
	if supervisor.owner != owner {
		supervisor.owner = owner
		supervisor.controller = recovery.NewConnectionController()
		supervisor.controller.RequestConnection(true)
		supervisor.lease = 0
	}
	if !errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) {
		return cstr("")
	}
	c := supervisor.controller
	now := time.Since(clockStart).Milliseconds()
	c.ObserveUnderlay(C.GoString(underlay))
	// A completed launch publishes its new PID. Seeing the dead owner again
	// after the host's launch wait counts as a failed attempt for this epoch.
	if supervisor.lease != 0 {
		c.CompleteAttempt(supervisor.lease, false, true, now)
	}
	supervisor.lease = c.NextAttempt(now)
	if supervisor.lease == 0 {
		return cstr("")
	}
	return cstr(strconv.Itoa(pid))
}
