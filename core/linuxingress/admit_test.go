//go:build linux && !android

package linuxingress

import (
	"os"
	"testing"
)

func TestAdmitLeavesNSSSwitchUntouched(t *testing.T) {
	before, err := os.ReadFile("/etc/nsswitch.conf")
	if err != nil {
		t.Fatal(err)
	}
	for _, ready := range []bool{false, true} {
		for _, nscd := range []bool{false, true} {
			_ = Admit("hosts: files resolve [!UNAVAIL=return] dns\n", ready, nscd)
			_ = Admit("hosts: files dns\n", ready, nscd)
		}
	}
	after, err := os.ReadFile("/etc/nsswitch.conf")
	if err != nil {
		t.Fatal(err)
	}
	if string(before) != string(after) {
		t.Fatal("Admit rewrote /etc/nsswitch.conf")
	}
}

func TestAdmitResolveRequiresInstalledFront(t *testing.T) {
	resolve := []string{
		"hosts: files resolve [!UNAVAIL=return] dns\n",
		"hosts: files resolve[!UNAVAIL=return]dns\n",
		"hosts: resolve [!UNAVAIL=return] files myhostname dns\n",
		"hosts: files resolve\n",
	}
	for _, s := range resolve {
		if err := Admit(s, false, false); err == nil {
			t.Fatalf("admitted resolve without a front: %q", s)
		}
		if err := Admit(s, true, false); err != nil {
			t.Fatalf("ready front rejected %q: %v", s, err)
		}
		if err := Admit(s, true, true); err == nil {
			t.Fatalf("nscd admitted with a front: %q", s)
		}
	}
	plain := []string{
		"hosts: files dns\n",
		"hosts: files mdns4_minimal [NOTFOUND=return] dns myhostname # local names\n",
		"passwd: files systemd\nhosts: files[NOTFOUND=continue]dns\n",
	}
	for _, s := range plain {
		if err := Admit(s, false, false); err != nil {
			t.Fatalf("files dns rejected: %q: %v", s, err)
		}
		if err := Admit(s, false, true); err == nil {
			t.Fatalf("nscd admitted for %q", s)
		}
	}
	for _, s := range []string{
		"hosts: files unknown dns",
		"hosts: files",
		"passwd: files",
		"hosts: files dns\nhosts: files dns",
		"hosts: files [SUCCESS=return dns",
		"hosts: files ] dns",
		"hosts: files [[SUCCESS=return]] dns",
		"hosts: files unknown resolve",
	} {
		if err := Admit(s, true, false); err == nil {
			t.Fatalf("admitted unsupported declaration %q", s)
		}
	}
	if err := Admit(string(make([]byte, 16385)), true, false); err == nil {
		t.Fatal("admitted an oversized declaration")
	}
}
