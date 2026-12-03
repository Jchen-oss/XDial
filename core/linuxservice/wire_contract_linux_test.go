//go:build linux && !android

package linuxservice

import (
	"bytes"
	"encoding/json"
	"testing"
)

func TestControlStatusWireKeys(t *testing.T) {
	encoded, err := json.Marshal(Status{Instance: "inst", Revision: 2, Connection: json.RawMessage(`{"phase":"disconnected"}`)})
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"instance", "networkObserverFailed", "revision", "connection", "cleanupRequired"} {
		if !bytes.Contains(encoded, []byte(`"`+key+`"`)) {
			t.Fatalf("missing %s in %s", key, encoded)
		}
	}
	mutation, err := json.Marshal(Mutation{ExpectedInstance: "inst", ExpectedRevision: 2, Profile: json.RawMessage(`{"active_scenario_id":"one"}`)})
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"expectedInstance", "expectedRevision", "profile"} {
		if !bytes.Contains(mutation, []byte(`"`+key+`"`)) {
			t.Fatalf("missing %s in %s", key, mutation)
		}
	}
}
