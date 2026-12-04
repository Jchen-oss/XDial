package windowsdesktop

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestLibraryRoundTripRejectsTamper(t *testing.T) {
	dir := t.TempDir()
	keys := &MemoryKeys{}
	store, err := LoadOrCreate(dir, keys)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = store.Runtime(); err != nil {
		t.Fatal(err)
	}
	other := &MemoryKeys{}
	if _, err = Load(dir, other); err == nil {
		t.Fatal("wrong key decrypted the library")
	}
	path := filepath.Join(dir, LibraryFileName)
	sealed, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	sealed[len(sealed)-1] ^= 1
	if err = os.WriteFile(path, sealed, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err = Load(dir, keys); err == nil {
		t.Fatal("tampered library was accepted")
	}
	if _, err = LoadOrCreate(dir, keys); err == nil {
		t.Fatal("unreadable library was recreated")
	}
}

func TestSelectScenarioWhileDisconnectedDoesNotDial(t *testing.T) {
	store := newStore(t)
	fake := &fakeService{err: errors.New("down")}
	controller := New(store, fake)
	id := activeID(t, store)
	view, err := controller.SelectScenario(context.Background(), id)
	if err != nil {
		t.Fatal(err)
	}
	if view.ServiceUp {
		t.Fatal("missing service looked available")
	}
	for _, op := range fake.ops {
		if op != "status" {
			t.Fatalf("disconnected selection mutated the service: %v", fake.ops)
		}
	}
}

func TestConnectSendsProfileNotPathAndShowsIngressUnavailable(t *testing.T) {
	store := newStore(t)
	fake := &fakeService{status: Status{
		Instance: "inst", Revision: 3,
		Connection:   json.RawMessage(`{"desired":false,"phase":"disconnected"}`),
		Ingress:      "unavailable",
		IngressScope: "wfp-absent",
	}}
	fake.onCall = func(op string, profile string) (string, Status) {
		if strings.Contains(profile, `\\`) || strings.Contains(profile, `"pid"`) {
			t.Fatalf("profile carried a path or identity claim: %s", profile)
		}
		if op == "connect" && (len(profile) == 0 || profile[0] != '{') {
			t.Fatalf("connect profile = %q", profile)
		}
		return "ingress_unavailable", fake.status
	}
	controller := New(store, fake)
	view, err := controller.Connect(context.Background())
	if err == nil || view.Code != "ingress_unavailable" {
		t.Fatalf("view=%+v err=%v", view, err)
	}
	if !strings.Contains(view.IngressText(), "流量没有被接管") {
		t.Fatalf("ingress text %q", view.IngressText())
	}
	if len(fake.ops) == 0 || fake.ops[0] != "status" || fake.ops[1] != "connect" {
		t.Fatalf("ops %v", fake.ops)
	}
}

func TestDisconnectOmitsProfile(t *testing.T) {
	store := newStore(t)
	fake := &fakeService{status: Status{Instance: "inst", Revision: 1, Connection: json.RawMessage(`{"desired":true,"phase":"connected"}`), Ingress: "unavailable", IngressScope: "wfp-absent"}}
	fake.onCall = func(op, profile string) (string, Status) {
		if op == "disconnect" && profile != "" {
			t.Fatalf("disconnect sent a profile")
		}
		next := fake.status
		next.Connection = json.RawMessage(`{"desired":false,"phase":"disconnected"}`)
		return "ok", next
	}
	view, err := New(store, fake).Disconnect(context.Background())
	if err != nil || view.Desired || view.Phase != "disconnected" {
		t.Fatalf("view=%+v err=%v", view, err)
	}
}

func TestRevisionConflictRetriesOnce(t *testing.T) {
	store := newStore(t)
	fake := &fakeService{status: Status{Instance: "inst", Revision: 8, Connection: json.RawMessage(`{"desired":false,"phase":"disconnected"}`), Ingress: "unavailable", IngressScope: "wfp-absent"}}
	calls := 0
	fake.onCall = func(op, profile string) (string, Status) {
		calls++
		if calls == 1 {
			return "revision_conflict", fake.status
		}
		next := fake.status
		next.Revision = 9
		next.Connection = json.RawMessage(`{"desired":true,"phase":"waiting_network"}`)
		return "waiting_network", next
	}
	view, err := New(store, fake).Connect(context.Background())
	if err != nil || view.Phase != "waiting_network" || calls != 2 {
		t.Fatalf("view=%+v err=%v calls=%d", view, err, calls)
	}
}

type fakeService struct {
	status Status
	err    error
	ops    []string
	onCall func(op, profile string) (string, Status)
}

func (f *fakeService) Status(context.Context) (Status, error) {
	f.ops = append(f.ops, "status")
	if f.err != nil {
		return Status{}, f.err
	}
	return f.status, nil
}

func (f *fakeService) Call(_ context.Context, operation string, status Status, profile string) (string, Status, error) {
	f.ops = append(f.ops, operation)
	if status.Instance != f.status.Instance {
		return "", Status{}, errors.New("instance")
	}
	code, next := f.onCall(operation, profile)
	return code, next, nil
}

func newStore(t *testing.T) *Store {
	t.Helper()
	store, err := LoadOrCreate(t.TempDir(), &MemoryKeys{})
	if err != nil {
		t.Fatal(err)
	}
	return store
}

func activeID(t *testing.T, store *Store) string {
	t.Helper()
	scenes, err := store.Scenarios()
	if err != nil || len(scenes) == 0 {
		t.Fatalf("scenarios: %v %v", err, scenes)
	}
	for _, scene := range scenes {
		if scene.Active {
			return scene.ID
		}
	}
	return scenes[0].ID
}

func TestLoadOrCreateCreatesMissingDirectory(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "missing", "configuration")
	store, err := LoadOrCreate(dir, &MemoryKeys{})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = store.Runtime(); err != nil {
		t.Fatal(err)
	}
}

func TestImportConvertsTwoSingBoxDocuments(t *testing.T) {
	store := newStore(t)
	raw := `{"outbounds":[{"type":"direct","tag":"direct"},{"type":"trojan","tag":"node","server":"192.0.2.10","server_port":443,"password":"test-only","tls":{"enabled":true,"server_name":"proxy.example"}}],"route":{"final":"direct"}}`
	if err := store.ImportProfile(raw, "文档"); err != nil {
		t.Fatal(err)
	}
	second := `{"outbounds":[{"type":"direct","tag":"direct"},{"type":"trojan","tag":"node2","server":"192.0.2.11","server_port":443,"password":"test-only","tls":{"enabled":true,"server_name":"proxy.example"}}],"route":{"final":"direct"}}`
	if err := store.ImportProfile(second, "第二份"); err != nil {
		t.Fatalf("second import: %v", err)
	}
	runtime, err := store.Runtime()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(runtime, "192.0.2.10") || !strings.Contains(runtime, "192.0.2.11") {
		t.Fatalf("imported resources missing: %s", runtime)
	}
}
