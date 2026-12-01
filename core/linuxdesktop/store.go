//go:build linux && !android

package linuxdesktop

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/kafeifei/xdial/core/config"
	"golang.org/x/sys/unix"
)

const (
	LibraryFileName = "profiles.enc"
	lockFileName    = "profiles.lock"
	// libraryAAD matches the macOS shared library envelope.
	libraryAAD = "XDial Profile Library v1"
	maxLibrary = 32 << 20
	maxImport  = 8 << 20
)

var (
	ErrAbsent     = errors.New("configuration absent")
	ErrUnreadable = errors.New("configuration unreadable")
	ErrConflict   = errors.New("configuration conflict")
	ErrNoScenario = errors.New("no scenario")
)

// KeyStore returns the 32-byte library key. create is true only when no
// library file exists yet. A missing key must not mint a replacement for an
// existing file.
type KeyStore interface {
	LoadKey(create bool) ([]byte, error)
}

// MemoryKeys is an in-process key store for tests.
type MemoryKeys struct {
	key []byte
}

func (m *MemoryKeys) LoadKey(create bool) ([]byte, error) {
	if len(m.key) != 32 {
		if !create {
			return nil, ErrUnreadable
		}
		m.key = make([]byte, 32)
		if _, err := rand.Read(m.key); err != nil {
			return nil, err
		}
	}
	return append([]byte(nil), m.key...), nil
}

// Store is one process's view of the shared encrypted library.
type Store struct {
	dir    string
	keys   KeyStore
	text   string
	digest [32]byte
	absent bool
	ready  bool
}

func (s *Store) libraryPath() string { return filepath.Join(s.dir, LibraryFileName) }
func (s *Store) lockPath() string    { return filepath.Join(s.dir, lockFileName) }

// Load reads an existing library. An absent file is ErrAbsent. An unreadable
// file is left untouched.
func Load(dir string, keys KeyStore) (*Store, error) {
	if keys == nil {
		return nil, ErrUnreadable
	}
	store := &Store{dir: dir, keys: keys}
	sealed, err := readSealed(store.libraryPath())
	if err != nil {
		return nil, err
	}
	if sealed == nil {
		store.absent = true
		store.ready = true
		return store, ErrAbsent
	}
	key, err := keys.LoadKey(false)
	if err != nil {
		return nil, ErrUnreadable
	}
	plain, err := openLibrary(key, sealed)
	if err != nil {
		return nil, ErrUnreadable
	}
	if _, err = config.ProfileLibraryRuntime(string(plain)); err != nil {
		return nil, ErrUnreadable
	}
	store.text = string(plain)
	store.digest = sha256.Sum256(sealed)
	store.ready = true
	return store, nil
}

// LoadOrCreate opens the shared library or creates the direct-only default
// when the file is absent. Unreadable files are not replaced.
func LoadOrCreate(dir string, keys KeyStore) (*Store, error) {
	store, err := Load(dir, keys)
	if err == nil {
		return store, nil
	}
	if !errors.Is(err, ErrAbsent) {
		return nil, err
	}
	created, err := config.NewProfileLibrary("")
	if err != nil {
		return nil, err
	}
	store.text = created
	if err = store.Save(created); err != nil {
		if !errors.Is(err, ErrConflict) {
			return nil, err
		}
		return Load(dir, keys)
	}
	return store, nil
}

func (s *Store) Text() (string, error) {
	if !s.ready || s.absent {
		return "", ErrAbsent
	}
	return s.text, nil
}

func (s *Store) Runtime() (string, error) {
	text, err := s.Text()
	if err != nil {
		return "", err
	}
	return config.ProfileLibraryRuntime(text)
}

// Save writes text if the ciphertext still matches the last load.
func (s *Store) Save(text string) error {
	if !s.ready {
		return ErrUnreadable
	}
	if len(text) == 0 || len(text) > maxLibrary {
		return ErrUnreadable
	}
	if _, err := config.ProfileLibraryRuntime(text); err != nil {
		return err
	}
	return s.commit(text)
}

func (s *Store) commit(text string) error {
	lock, current, err := s.lockLibrary()
	if err != nil {
		return err
	}
	defer unlockLibrary(lock)
	if current == nil {
		if !s.absent {
			return ErrConflict
		}
	} else if sha256.Sum256(current) != s.digest {
		return ErrConflict
	}
	return s.writeLocked(text, current == nil)
}

// Lease is the shared library lock. It must cover a service mutation and the
// following save so a conflicting writer cannot land between them.
type Lease struct {
	store *Store
	file  *os.File
}

func (s *Store) Lease() (*Lease, error) {
	if !s.ready || s.absent {
		return nil, ErrAbsent
	}
	lock, current, err := s.lockLibrary()
	if err != nil {
		return nil, err
	}
	if current == nil || sha256.Sum256(current) != s.digest {
		unlockLibrary(lock)
		return nil, ErrConflict
	}
	return &Lease{store: s, file: lock}, nil
}

func (l *Lease) Close() {
	if l == nil || l.file == nil {
		return
	}
	unlockLibrary(l.file)
	l.file = nil
}

func (l *Lease) Commit(text string) error {
	if l == nil || l.file == nil {
		return ErrUnreadable
	}
	if len(text) == 0 || len(text) > maxLibrary {
		return ErrUnreadable
	}
	if _, err := config.ProfileLibraryRuntime(text); err != nil {
		return err
	}
	return l.store.writeLocked(text, false)
}

func (s *Store) lockLibrary() (*os.File, []byte, error) {
	if err := os.MkdirAll(s.dir, 0o700); err != nil {
		return nil, nil, err
	}
	info, err := os.Lstat(s.dir)
	if err != nil {
		return nil, nil, err
	}
	if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return nil, nil, ErrUnreadable
	}
	lock, err := os.OpenFile(s.lockPath(), os.O_RDWR|os.O_CREATE|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0o600)
	if err != nil {
		return nil, nil, ErrUnreadable
	}
	if err = unix.Flock(int(lock.Fd()), unix.LOCK_EX|unix.LOCK_NB); err != nil {
		lock.Close()
		return nil, nil, ErrConflict
	}
	current, err := readSealed(s.libraryPath())
	if err != nil {
		unlockLibrary(lock)
		return nil, nil, err
	}
	return lock, current, nil
}

func unlockLibrary(lock *os.File) {
	if lock == nil {
		return
	}
	_ = unix.Flock(int(lock.Fd()), unix.LOCK_UN)
	lock.Close()
}

func (s *Store) writeLocked(text string, creating bool) error {
	key, err := s.keys.LoadKey(creating)
	if err != nil {
		return ErrUnreadable
	}
	sealed, err := sealLibrary(key, []byte(text))
	if err != nil {
		return err
	}
	if err = writeSealed(s.libraryPath(), sealed); err != nil {
		return err
	}
	s.digest = sha256.Sum256(sealed)
	s.text = text
	s.absent = false
	return nil
}

// Scenario is one user-facing binding target.
type Scenario struct {
	ID     string
	Name   string
	Active bool
}

func (s *Store) Scenarios() ([]Scenario, error) {
	runtime, err := s.Runtime()
	if err != nil {
		return nil, err
	}
	return scenariosFromRuntime(runtime)
}

func scenariosFromRuntime(runtime string) ([]Scenario, error) {
	var doc struct {
		Active string `json:"active_scenario_id"`
		Items  []struct {
			ID   string `json:"id"`
			Name string `json:"name"`
		} `json:"scenarios"`
	}
	if err := json.Unmarshal([]byte(runtime), &doc); err != nil {
		return nil, err
	}
	out := make([]Scenario, 0, len(doc.Items))
	for _, item := range doc.Items {
		if item.ID == "" {
			continue
		}
		name := item.Name
		if name == "" {
			name = item.ID
		}
		out = append(out, Scenario{ID: item.ID, Name: name, Active: item.ID == doc.Active})
	}
	return out, nil
}

// PreviewScenario returns the library and runtime after selecting id, without writing.
func (s *Store) PreviewScenario(id string) (string, string, error) {
	text, err := s.Text()
	if err != nil {
		return "", "", err
	}
	runtime, err := config.ProfileLibraryRuntime(text)
	if err != nil {
		return "", "", err
	}
	scenes, err := scenariosFromRuntime(runtime)
	if err != nil {
		return "", "", err
	}
	found := false
	for _, scene := range scenes {
		if scene.ID == id {
			found = true
			break
		}
	}
	if !found {
		return "", "", ErrNoScenario
	}
	var doc map[string]json.RawMessage
	if err = json.Unmarshal([]byte(runtime), &doc); err != nil {
		return "", "", err
	}
	encoded, err := json.Marshal(id)
	if err != nil {
		return "", "", err
	}
	doc["active_scenario_id"] = encoded
	draft, err := json.Marshal(doc)
	if err != nil {
		return "", "", err
	}
	next, err := config.ApplyProfileLibrarySelection(text, string(draft))
	if err != nil {
		return "", "", err
	}
	projected, err := config.ProfileLibraryRuntime(next)
	if err != nil {
		return "", "", err
	}
	return next, projected, nil
}

// ImportProfile adds a user-selected profile document. It does not connect.
func (s *Store) ImportProfile(raw, name string) error {
	text, err := s.Text()
	if err != nil {
		return err
	}
	name = strings.TrimSpace(name)
	if name == "" || len([]rune(name)) > 80 {
		return fmt.Errorf("source name required")
	}
	if len(raw) == 0 || len(raw) > maxImport {
		return fmt.Errorf("profile exceeds import limit")
	}
	sourceID, err := config.NewProfileSourceID()
	if err != nil {
		return err
	}
	profile, err := config.ImportProfileDocument([]byte(raw), sourceID)
	if err != nil {
		return err
	}
	encoded, err := json.Marshal(profile)
	if err != nil {
		return err
	}
	preview, err := config.PreviewProfileLibraryImport(text, string(encoded), name, sourceID, false)
	if err != nil {
		return err
	}
	next, err := config.CommitProfileLibraryPreview(text, preview)
	if err != nil {
		return err
	}
	return s.Save(next)
}

func sealLibrary(key, plain []byte) ([]byte, error) {
	if len(key) != 32 || len(plain) == 0 || len(plain) > maxLibrary {
		return nil, ErrUnreadable
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err = rand.Read(nonce); err != nil {
		return nil, err
	}
	sealed := aead.Seal(nil, nonce, plain, []byte(libraryAAD))
	return append(nonce, sealed...), nil
}

func openLibrary(key, sealed []byte) ([]byte, error) {
	if len(key) != 32 || len(sealed) < 12+16 || len(sealed) > maxLibrary+28 {
		return nil, ErrUnreadable
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	if len(sealed) < aead.NonceSize()+aead.Overhead() {
		return nil, ErrUnreadable
	}
	plain, err := aead.Open(nil, sealed[:aead.NonceSize()], sealed[aead.NonceSize():], []byte(libraryAAD))
	if err != nil {
		return nil, ErrUnreadable
	}
	return plain, nil
}

func readSealed(path string) ([]byte, error) {
	file, err := os.OpenFile(path, os.O_RDONLY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, ErrUnreadable
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return nil, ErrUnreadable
	}
	if !info.Mode().IsRegular() || info.Size() > maxLibrary+28 {
		return nil, ErrUnreadable
	}
	buf := make([]byte, info.Size()+1)
	n, err := io.ReadFull(file, buf)
	if err != nil && !errors.Is(err, io.ErrUnexpectedEOF) && !errors.Is(err, io.EOF) {
		return nil, ErrUnreadable
	}
	if n == 0 || n > maxLibrary+28 {
		return nil, ErrUnreadable
	}
	return buf[:n], nil
}

func writeSealed(path string, sealed []byte) error {
	temp := path + ".tmp"
	info, err := os.Lstat(temp)
	if err == nil {
		if info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() {
			return ErrUnreadable
		}
		if err = os.Remove(temp); err != nil {
			return ErrUnreadable
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return ErrUnreadable
	}
	file, err := os.OpenFile(temp, os.O_WRONLY|os.O_CREATE|os.O_EXCL|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0o600)
	if err != nil {
		return ErrUnreadable
	}
	ok := false
	defer func() {
		if !ok {
			file.Close()
			os.Remove(temp)
		}
	}()
	if _, err = file.Write(sealed); err != nil {
		return err
	}
	if err = file.Sync(); err != nil {
		return err
	}
	if err = file.Close(); err != nil {
		return err
	}
	if err = os.Rename(temp, path); err != nil {
		return err
	}
	if err = os.Chmod(path, 0o600); err != nil {
		return err
	}
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	err = dir.Sync()
	dir.Close()
	if err != nil {
		return err
	}
	ok = true
	return nil
}
