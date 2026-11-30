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
