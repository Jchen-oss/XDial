//go:build linux && !android

package linuxservice

import (
	"testing"

	"github.com/kafeifei/xdial/core/linuxingress"
)

func TestNSSIngressAdmission(t *testing.T) {
	for _, s := range []string{
		"hosts: files dns\n", "hosts: files mdns4_minimal [NOTFOUND=return] dns myhostname # local names\n",
		"passwd: files systemd\nhosts: files[NOTFOUND=continue]dns\n",
	} {
		if e := validateNSSHosts(s); e != nil {
			t.Errorf("valid hosts declaration: %v", e)
		}
	}
	for _, s := range []string{
		"hosts: files resolve [!UNAVAIL=return] dns", "hosts: files resolve[!UNAVAIL=return]dns",
		"hosts: files unknown dns", "hosts: files", "passwd: files", "hosts: files dns\nhosts: files dns",
		"hosts: files [SUCCESS=return dns", "hosts: files ] dns", "hosts: files [[SUCCESS=return]] dns",
	} {
		if e := validateNSSHosts(s); e == nil {
			t.Errorf("accepted unsupported hosts declaration %q", s)
		}
	}
}

func TestProductionNSSGateStillRefusesResolve(t *testing.T) {
	line := "hosts: files resolve [!UNAVAIL=return] dns\n"
	if e := validateNSSHosts(line); e == nil {
		t.Fatal("production hosts gate admitted resolve")
	}
	if e := linuxingress.Admit(line, true, false); e != nil {
		t.Fatal(e)
	}
	if e := linuxingress.Admit(line, true, true); e == nil {
		t.Fatal("nscd admitted")
	}
}
