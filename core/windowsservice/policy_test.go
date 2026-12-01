package windowsservice

import (
	"encoding/json"
	"testing"
)

func TestParsePolicyRejectsRoutesAndLooseSIDs(t *testing.T) {
	ok, err := json.Marshal(map[string]any{
		"version": 1, "pipe": "xdial.control",
		"userSID": "S-1-5-21-1-2-3-4", "logonSID": "S-1-5-5-1-2",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = parsePolicy(ok); err != nil {
		t.Fatal(err)
	}
	samples := []map[string]any{
		{"version": 1, "pipe": "X", "userSID": "S-1-5-21-1-2-3-4", "logonSID": "S-1-5-5-1-2"},
		{"version": 1, "pipe": "ok", "userSID": "S-1-5-21-1-2-3-4", "logonSID": "S-1-5-21-9", "route": "0.0.0.0/0"},
		{"version": 2, "pipe": "ok", "userSID": "S-1-5-21-1-2-3-4", "logonSID": "S-1-5-5-1-2"},
		{"version": 1, "pipe": "ok", "userSID": "S-1-5-5-1-2", "logonSID": "S-1-5-5-1-2"},
	}
	for _, sample := range samples {
		raw, err := json.Marshal(sample)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = parsePolicy(raw); err == nil {
			t.Fatalf("accepted %s", raw)
		}
	}
}

func TestPolicyWriteAllowsOnlyServicePrincipals(t *testing.T) {
	service := "S-1-5-21-1-2-3-4"
	for _, sid := range []string{"S-1-5-18", "S-1-5-32-544", service} {
		if !policyWriteAllowed(sid, service) {
			t.Fatalf("rejected trusted writer %s", sid)
		}
	}
	for _, sid := range []string{"S-1-5-4", "S-1-5-11", "S-1-5-32-545", "S-1-1-0", "S-1-5-5-1-2", "S-1-5-21-9-9-9-9", ""} {
		if policyWriteAllowed(sid, service) {
			t.Fatalf("accepted untrusted writer %s", sid)
		}
	}
	if policyWriteAllowed(service, "") {
		t.Fatal("empty service identity matched itself")
	}
}

func TestReadOnlyCompositeIsNotPolicyWrite(t *testing.T) {
	const readControl = 0x00020000
	const synchronize = 0x00100000
	const readData = 0x00000001
	const readAttributes = 0x00000080
	const readEA = 0x00000008
	readOnly := uint32(readControl | synchronize | readData | readAttributes | readEA)
	if accessMutatesPolicy(readOnly) {
		t.Fatal("read/execute composite counted as write")
	}
	if !accessMutatesPolicy(accessWriteData) || !accessMutatesPolicy(accessGenericWrite) || !accessMutatesPolicy(accessGenericAll) {
		t.Fatal("mutating rights were ignored")
	}
}
