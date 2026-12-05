//go:build windows

package windowsdesktop

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestDPAPIKeyRoundTrip(t *testing.T) {
	keys := DPAPIKeys{Dir: t.TempDir()}
	created, err := keys.LoadKey(true)
	if err != nil || len(created) != 32 {
		t.Fatalf("create: %v", err)
	}
	loaded, err := keys.LoadKey(false)
	if err != nil || !bytes.Equal(created, loaded) {
		t.Fatalf("reload: %v", err)
	}
	if _, err = os.Stat(filepath.Join(keys.Dir, "library.key.tmp")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("temporary key left behind: %v", err)
	}
}

func TestDamagedKeyIsReplacedOnlyWhenCreating(t *testing.T) {
	keys := DPAPIKeys{Dir: t.TempDir()}
	path := filepath.Join(keys.Dir, "library.key")
	if err := os.WriteFile(path, []byte("half-written"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := keys.LoadKey(false); !errors.Is(err, ErrUnreadable) {
		t.Fatalf("damaged key without create: %v", err)
	}
	fresh, err := keys.LoadKey(true)
	if err != nil || len(fresh) != 32 {
		t.Fatalf("replace damaged key: %v", err)
	}
	loaded, err := keys.LoadKey(false)
	if err != nil || !bytes.Equal(fresh, loaded) {
		t.Fatalf("replaced key not persisted: %v", err)
	}
}

func TestStaleTemporaryKeyDoesNotBlockCreate(t *testing.T) {
	keys := DPAPIKeys{Dir: t.TempDir()}
	if err := os.WriteFile(filepath.Join(keys.Dir, "library.key.tmp"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := keys.LoadKey(true); err != nil {
		t.Fatalf("create with stale temporary file: %v", err)
	}
}

func TestStoreWithDPAPIKeysSurvivesReopen(t *testing.T) {
	dir := t.TempDir()
	store, err := LoadOrCreate(dir, DPAPIKeys{Dir: dir})
	if err != nil {
		t.Fatal(err)
	}
	want, _ := store.Text()
	reopened, err := Load(dir, DPAPIKeys{Dir: dir})
	if err != nil {
		t.Fatal(err)
	}
	if got, _ := reopened.Text(); got != want {
		t.Fatal("library changed across reopen")
	}
}

func TestBlockedKeyReplaceReportsBusy(t *testing.T) {
	dir := t.TempDir()
	blockRename(t, -1)
	if _, err := (DPAPIKeys{Dir: dir}).LoadKey(true); !errors.Is(err, ErrBusy) {
		t.Fatalf("key replace while blocked: %v", err)
	}
	if _, err := LoadOrCreate(dir, DPAPIKeys{Dir: dir}); !errors.Is(err, ErrBusy) {
		t.Fatalf("library create while key replace blocked: %v", err)
	}
}
