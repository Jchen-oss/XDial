package windowsdesktop

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestControlProfileCodeChecksFieldsNotRawText(t *testing.T) {
	cases := []struct {
		name, profile, want string
	}{
		{"escaped newline after colon", `{"note":"a:\n"}`, ""},
		{"url", `{"url":"https://example.com/rules.srs"}`, ""},
		{"pid as a value", `{"name":"pid"}`, ""},
		{"drive path", `{"path":"C:\\Users\\me\\rules.srs"}`, "profile_contains_local_path"},
		{"forward-slash drive path", `{"rules":[{"path":"d:/rules.srs"}]}`, "profile_contains_local_path"},
		{"unc path", `{"path":"\\\\server\\share\\x"}`, "profile_contains_local_path"},
		{"pid key", `{"route":{"PID":42}}`, "profile_contains_local_path"},
		{"path inside a string", `{"name":"backup C:\\Users\\me\\x.txt"}`, "profile_contains_local_path"},
		{"path as a key", `{"C:\\Users\\me\\x.txt":true}`, "profile_contains_local_path"},
		{"file url with drive", `{"url":"file://C:\\rules.srs"}`, "profile_contains_local_path"},
		{"file url triple slash", `{"url":"FILE:///c:/rules.srs"}`, "profile_contains_local_path"},
		{"drive after separator", `{"url":"x;d:/rules.srs"}`, "profile_contains_local_path"},
		{"scheme-like word", `{"note":"see https://example.com and mailto:a@b"}`, ""},
		{"time of day", `{"note":"10:30 at noon"}`, ""},
		{"invalid json", `{"a":`, "invalid_profile"},
		{"trailing data", `{} {}`, "invalid_profile"},
		{"empty", ``, "profile_exceeds_control_limit"},
	}
	for _, tc := range cases {
		if got := controlProfileCode(tc.profile); got != tc.want {
			t.Errorf("%s: got %q want %q", tc.name, got, tc.want)
		}
	}
}

func TestRuntimeProfilePassesControlCheck(t *testing.T) {
	store := newStore(t)
	runtime, err := store.Runtime()
	if err != nil {
		t.Fatal(err)
	}
	if code := controlProfileCode(runtime); code != "" {
		t.Fatalf("library runtime rejected: %s", code)
	}
}

func blockRename(t *testing.T, failures int) *int {
	t.Helper()
	calls := 0
	original := renameFile
	renameFile = func(from, to string) error {
		calls++
		if failures < 0 || calls <= failures {
			return errors.New("sharing violation")
		}
		return original(from, to)
	}
	t.Cleanup(func() { renameFile = original })
	return &calls
}

func TestSaveReportsBusyAndKeepsOriginalWhenReplaceIsBlocked(t *testing.T) {
	store := newStore(t)
	text, err := store.Text()
	if err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(store.libraryPath())
	if err != nil {
		t.Fatal(err)
	}
	calls := blockRename(t, -1)
	saveErr := store.Save(text)
	if !errors.Is(saveErr, ErrBusy) {
		t.Fatalf("save error %v, want ErrBusy", saveErr)
	}
	if *calls != renameAttempts {
		t.Fatalf("rename attempts %d, want %d", *calls, renameAttempts)
	}
	after, err := os.ReadFile(store.libraryPath())
	if err != nil || string(after) != string(before) {
		t.Fatalf("original library changed: %v", err)
	}
	if _, err = os.Stat(store.libraryPath() + ".tmp"); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("temporary file left behind: %v", err)
	}
	view, err := (&Controller{store: store}).fail(saveErr)
	if view.Code != "configuration_busy" || !strings.Contains(Explain(view.Code), "稍后再试") {
		t.Fatalf("busy shown as %q (%v)", view.Code, err)
	}
}

func TestSaveRetriesTransientReplaceFailure(t *testing.T) {
	store := newStore(t)
	text, err := store.Text()
	if err != nil {
		t.Fatal(err)
	}
	blockRename(t, 2)
	if err = store.Save(text); err != nil {
		t.Fatalf("transient failure not retried: %v", err)
	}
}

func TestImportShowsBusyInsteadOfInvalidProfile(t *testing.T) {
	store := newStore(t)
	blockRename(t, -1)
	raw := `{"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}}`
	view, err := New(store, nil).Import(t.Context(), raw, "文档")
	if view.Code != "configuration_busy" || err == nil {
		t.Fatalf("import while busy shown as %q (%v)", view.Code, err)
	}
}

func TestLoadMissingDirectoryIsAbsentAndCreatesNothing(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "missing")
	if _, err := Load(dir, &MemoryKeys{}); !errors.Is(err, ErrAbsent) {
		t.Fatalf("load error %v, want ErrAbsent", err)
	}
	if _, err := os.Stat(dir); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("read created the directory: %v", err)
	}
}

type busyKeys struct{}

func (busyKeys) LoadKey(bool) ([]byte, error) { return nil, ErrBusy }

func TestCreatingLibraryKeepsBusyKeyError(t *testing.T) {
	_, err := LoadOrCreate(t.TempDir(), busyKeys{})
	if !errors.Is(err, ErrBusy) {
		t.Fatalf("busy key reported as %v", err)
	}
}
