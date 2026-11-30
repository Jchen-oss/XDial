//go:build windows

package windowsservice

import "golang.org/x/sys/windows/svc"

type scmHandler struct{ stateDir string }

// RunService is the SCM entry. The installer must set the service image path;
// this function does not create, register, or start a service.
func RunService(stateDir string) error {
	if stateDir == "" {
		return errStateRequired
	}
	return svc.Run(ServiceName, &scmHandler{stateDir: stateDir})
}

var errStateRequired = errState("service state directory required")

type errState string

func (e errState) Error() string { return string(e) }

func (h *scmHandler) Execute(_ []string, requests <-chan svc.ChangeRequest, changes chan<- svc.Status) (bool, uint32) {
	changes <- svc.Status{State: svc.StartPending}
	service, err := Open(h.stateDir)
	if err != nil {
		return false, 1
	}
	changes <- svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
	for request := range requests {
		switch request.Cmd {
		case svc.Interrogate:
			changes <- request.CurrentStatus
		case svc.Stop, svc.Shutdown:
			changes <- svc.Status{State: svc.StopPending}
			_ = service.Close()
			return false, 0
		}
	}
	_ = service.Close()
	return false, 0
}
