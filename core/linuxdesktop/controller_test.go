//go:build linux && !android

package linuxdesktop

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/controlpipe"
)

func TestLibraryRoundTripRejectsTamperAndConflict(t *testing.T) {
	dir := t.TempDir()
	keys := &MemoryKeys{}
	store, err := LoadOrCreate(dir, keys)
	if err != nil {
		t.Fatal(err)
	}
	runtime, err := store.Runtime()
	if err != nil || runtime == "" {
		t.Fatalf("runtime: %v %q", err, runtime)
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
	if got, err := os.ReadFile(path); err != nil || string(got) != string(sealed) {
		t.Fatal("unreadable library was replaced")
	}
	if _, err = LoadOrCreate(dir, keys); err == nil {
		t.Fatal("unreadable library was recreated")
	}
}

func TestSaveRejectsDigestConflict(t *testing.T) {
	dir := t.TempDir()
	keys := &MemoryKeys{}
	first, err := LoadOrCreate(dir, keys)
	if err != nil {
		t.Fatal(err)
	}
	second, err := Load(dir, keys)
	if err != nil {
		t.Fatal(err)
	}
	next, _, err := first.PreviewScenario(activeID(t, first))
	if err != nil {
		t.Fatal(err)
	}
	if err = first.Save(next); err != nil {
		t.Fatal(err)
	}
	if err = second.Save(next); err != ErrConflict {
		t.Fatalf("conflict = %v", err)
	}
}

func TestSelectScenarioWhileDisconnectedDoesNotDial(t *testing.T) {
	store := newStore(t)
	client := ServiceClient{Socket: filepath.Join(t.TempDir(), "missing.sock"), ServerUID: uint32(os.Getuid())}
	controller := New(store, client)
	id := activeID(t, store)
	view, err := controller.SelectScenario(context.Background(), id)
	if err != nil {
		t.Fatal(err)
	}
	if view.ServiceUp {
		t.Fatal("missing service looked available")
	}
	if view.Phase != "unavailable" {
		t.Fatalf("phase %s", view.Phase)
	}
}

func TestConnectPinsInstanceAndRetriesConflict(t *testing.T) {
	dir := t.TempDir()
	socket := filepath.Join(dir, "c.sock")
	var calls []string
	revision := uint64(4)
	server, err := controlpipe.ListenUnix(socket, uint32(os.Getuid()), func(_ context.Context, _ controlpipe.UnixIdentity, req controlpipe.Request) controlpipe.Response {
		calls = append(calls, req.Operation)
		status := serviceStatus{Instance: "inst", Revision: revision, Connection: json.RawMessage(`{"desired":false,"epoch":1,"phase":"disconnected","retry_at_ms":0}`)}
		payload, _ := json.Marshal(status)
		if req.Operation == "status" {
			return controlpipe.Response{Code: "ok", Payload: payload}
		}
		var body mutation
		if json.Unmarshal(req.Payload, &body) != nil || body.ExpectedInstance != "inst" || body.ExpectedRevision != revision {
			t.Errorf("mutation instance/revision = %+v", body)
		}
		if req.Operation == "connect" && len(calls) < 4 {
			return controlpipe.Response{Code: "revision_conflict", Payload: payload}
		}
		revision++
		status.Revision = revision
		status.Connection = json.RawMessage(`{"desired":true,"epoch":2,"phase":"connected","retry_at_ms":0}`)
		payload, _ = json.Marshal(status)
		if len(body.Profile) == 0 || body.Profile[0] != '{' {
			t.Errorf("profile was not a JSON object")
		}
		return controlpipe.Response{Code: "ok", Payload: payload}
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { server.Close() })
	controller := New(newStore(t), ServiceClient{Socket: socket, ServerUID: uint32(os.Getuid())})
	view, err := controller.Connect(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if view.Phase != "connected" || !view.Desired {
		t.Fatalf("view %+v", view)
	}
	if len(calls) < 3 || calls[0] != "status" || calls[1] != "connect" {
		t.Fatalf("calls %v", calls)
	}
}

func TestDisconnectOmitsProfileAndSwitchUsesService(t *testing.T) {
	dir := t.TempDir()
	socket := filepath.Join(dir, "c.sock")
	connected := false
	server, err := controlpipe.ListenUnix(socket, uint32(os.Getuid()), func(_ context.Context, _ controlpipe.UnixIdentity, req controlpipe.Request) controlpipe.Response {
		if req.Operation == "disconnect" {
			var body mutation
			if json.Unmarshal(req.Payload, &body) != nil || len(body.Profile) != 0 {
				t.Errorf("disconnect carried a profile: %s", req.Payload)
			}
			connected = false
		}
		if req.Operation == "switch" {
			connected = true
			var body mutation
			if json.Unmarshal(req.Payload, &body) != nil || len(body.Profile) == 0 {
				t.Errorf("switch missing profile")
			}
		}
		phase := "disconnected"
		desired := false
		if connected {
			phase = "connected"
			desired = true
		}
		status := serviceStatus{Instance: "inst", Revision: 1, Connection: json.RawMessage(`{"desired":` + boolJSON(desired) + `,"epoch":1,"phase":"` + phase + `","retry_at_ms":0}`)}
		payload, _ := json.Marshal(status)
		return controlpipe.Response{Code: "ok", Payload: payload}
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { server.Close() })
	store := newStore(t)
	controller := New(store, ServiceClient{Socket: socket, ServerUID: uint32(os.Getuid())})
	view, err := controller.Disconnect(context.Background())
	if err != nil || view.Desired {
		t.Fatalf("disconnect %v %+v", err, view)
	}
	connected = true
	imported := `{"lines":[{"id":"direct","type":"direct","enabled":true},{"id":"proxy","type":"shadowsocks","enabled":true,"ss_server":"127.0.0.2","ss_port":9,"ss_method":"none","ss_password":"non-secret"}],"scenarios":[{"id":"extra","name":"额外","default_line_id":"direct"}],"active_scenario_id":"extra"}`
	if _, err = config.ParseRuntimeProfile([]byte(imported)); err != nil {
		t.Fatal(err)
	}
	if err = store.ImportProfile(imported, "导入"); err != nil {
		t.Fatal(err)
	}
	scenes, err := store.Scenarios()
	if err != nil {
		t.Fatal(err)
	}
	var importedID string
	for _, scene := range scenes {
		if scene.ID != "default" {
			importedID = scene.ID
		}
	}
	if importedID == "" || importedID == "extra" {
		t.Fatalf("import did not convert the document: %+v", scenes)
	}
	view, err = controller.SelectScenario(context.Background(), importedID)
	if err != nil {
		t.Fatalf("switch %v", err)
	}
	if !view.ServiceUp {
		t.Fatalf("view %+v", view)
	}
	scenes, err = store.Scenarios()
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, scene := range scenes {
		if scene.ID == importedID && scene.Active {
			found = true
		}
	}
	if !found {
		t.Fatalf("scenarios %+v", scenes)
	}
}

func TestOversizedProfileIsRejectedBeforeDial(t *testing.T) {
	client := ServiceClient{Socket: filepath.Join(t.TempDir(), "missing.sock")}
	huge := make([]byte, controlpipe.MaxFrame)
	for i := range huge {
		huge[i] = 'a'
	}
	_, _, err := client.Call(context.Background(), "connect", serviceStatus{Instance: "inst"}, string(huge))
	if coded(err) != "profile_exceeds_control_limit" {
		t.Fatalf("err %v", err)
	}
}

func TestExplainKeepsRefusalVisible(t *testing.T) {
	if Explain("unsupported_native_resolver_ingress") == "" || Explain("ok") != "" {
		t.Fatal(Explain("unsupported_native_resolver_ingress"))
	}
	view := View{Phase: "connected", Desired: true}
	if view.StatusText() != "已连接" || view.ActionText() != "断开" {
		t.Fatalf("%s %s", view.StatusText(), view.ActionText())
	}
	if (View{Desired: true, Phase: "waiting_network"}).ActionText() != "取消" {
		t.Fatal(View{Desired: true, Phase: "waiting_network"}.ActionText())
	}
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
		t.Fatal(err)
	}
	return scenes[0].ID
}

func boolJSON(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func TestStaleLibraryDoesNotReachService(t *testing.T) {
	dir := t.TempDir()
	keys := &MemoryKeys{}
	store, err := LoadOrCreate(dir, keys)
	if err != nil {
		t.Fatal(err)
	}
	other, err := Load(dir, keys)
	if err != nil {
		t.Fatal(err)
	}
	current, err := other.Text()
	if err != nil {
		t.Fatal(err)
	}
	if err = other.Save(current); err != nil {
		t.Fatal(err)
	}
	socket := filepath.Join(t.TempDir(), "c.sock")
	server, err := controlpipe.ListenUnix(socket, uint32(os.Getuid()), func(_ context.Context, _ controlpipe.UnixIdentity, req controlpipe.Request) controlpipe.Response {
		t.Errorf("stale library reached service: %s", req.Operation)
		return controlpipe.Response{Code: "ok"}
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { server.Close() })
	controller := New(store, ServiceClient{Socket: socket, ServerUID: uint32(os.Getuid())})
	_, err = controller.SelectScenario(context.Background(), activeID(t, store))
	if !errors.Is(err, ErrConflict) {
		t.Fatalf("err %v", err)
	}
	_, err = controller.Connect(context.Background())
	if !errors.Is(err, ErrConflict) {
		t.Fatal(err)
	}
}

func TestOuterFrameLimitRejectedBeforeDial(t *testing.T) {
	client := ServiceClient{Socket: filepath.Join(t.TempDir(), "missing.sock")}
	status := serviceStatus{Instance: "inst", Revision: 1}
	for n := controlpipe.MaxFrame - 180; n < controlpipe.MaxFrame; n++ {
		profile := `{"k":"` + strings.Repeat("a", n) + `"}`
		body, err := json.Marshal(mutation{ExpectedInstance: status.Instance, ExpectedRevision: status.Revision, Profile: json.RawMessage(profile)})
		if err != nil {
			continue
		}
		request, err := json.Marshal(controlpipe.Request{Version: controlpipe.Version, ID: 1, Operation: "connect", Payload: body})
		if err != nil || len(body) >= controlpipe.MaxFrame || len(request) <= controlpipe.MaxFrame {
			continue
		}
		_, _, err = client.Call(context.Background(), "connect", status, profile)
		if coded(err) != "profile_exceeds_control_limit" {
			t.Fatalf("body %d request %d err %v", len(body), len(request), err)
		}
		return
	}
	t.Fatal("did not find a profile under the payload limit and over the request limit")
}

func TestImportConvertsSingBoxDocument(t *testing.T) {
	store := newStore(t)
	raw := `{"outbounds":[{"type":"direct","tag":"direct"},{"type":"trojan","tag":"node","server":"192.0.2.10","server_port":443,"password":"test-only","tls":{"enabled":true,"server_name":"proxy.example"}}],"route":{"final":"direct"}}`
	if err := store.ImportProfile(raw, "文档"); err != nil {
		t.Fatal(err)
	}
	runtime, err := store.Runtime()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(runtime, "192.0.2.10") {
		t.Fatalf("sing-box document was dropped: %s", runtime)
	}
}
