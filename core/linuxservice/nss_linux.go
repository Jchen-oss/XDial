//go:build linux && !android

package linuxservice

import (
	"errors"
	"io"
	"os"

	"github.com/kafeifei/xdial/core/linuxingress"
)

// A shared resolver's native IPC/cache loses the original application's socket
// identity. Do not silently admit that path as per-application DNS capture.
// linuxingress can attribute a caller, but this process has not installed that
// front on the system NSS path. frontReady stays false until an isolated guest
// proves applications actually use it.
func resolverIngressReady() error {
	f, e := os.Open("/etc/nsswitch.conf")
	if e != nil {
		return e
	}
	defer f.Close()
	b, e := io.ReadAll(io.LimitReader(f, 16385))
	if e != nil {
		return e
	}
	if len(b) > 16384 {
		return errors.New("NSS declaration exceeds bound")
	}
	_, e = os.Lstat("/run/nscd/socket")
	return linuxingress.Admit(string(b), false, !os.IsNotExist(e))
}

func validateNSSHosts(text string) error {
	return linuxingress.Admit(text, false, false)
}
