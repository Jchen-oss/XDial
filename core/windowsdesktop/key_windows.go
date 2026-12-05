//go:build windows

package windowsdesktop

import (
	"crypto/rand"
	"errors"
	"os"
	"path/filepath"
	"unsafe"

	"golang.org/x/sys/windows"
)

// DPAPIKeys keeps the library key in the user profile. It is never sent to
// the service.
type DPAPIKeys struct{ Dir string }

// LoadKey returns the library key. The store asks for create only while it
// holds the library lock and no library file exists, so a missing or damaged
// key at that point protects nothing and is replaced. Without create, a
// damaged key stays an error: the library sealed with it must not be
// silently orphaned.
func (k DPAPIKeys) LoadKey(create bool) ([]byte, error) {
	path := filepath.Join(k.Dir, "library.key")
	blob, err := os.ReadFile(path)
	if err == nil && len(blob) > 0 {
		key, openErr := unprotectKey(blob)
		if openErr == nil || !create {
			return key, openErr
		}
	} else if !create {
		return nil, ErrUnreadable
	} else if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, ErrUnreadable
	}
	key := make([]byte, 32)
	if _, err = rand.Read(key); err != nil {
		return nil, err
	}
	protected, err := protectKey(key)
	if err != nil {
		return nil, err
	}
	if err = writeFileAtomic(path, protected); err != nil {
		return nil, err
	}
	return key, nil
}

func protectKey(plain []byte) ([]byte, error) {
	in := bytesBlob(plain)
	var out windows.DataBlob
	err := windows.CryptProtectData(&in, nil, nil, 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &out)
	if err != nil {
		return nil, err
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(out.Data)))
	return append([]byte(nil), unsafe.Slice(out.Data, out.Size)...), nil
}

func unprotectKey(blob []byte) ([]byte, error) {
	in := bytesBlob(blob)
	var out windows.DataBlob
	err := windows.CryptUnprotectData(&in, nil, nil, 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &out)
	if err != nil {
		return nil, ErrUnreadable
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(out.Data)))
	key := append([]byte(nil), unsafe.Slice(out.Data, out.Size)...)
	if len(key) != 32 {
		return nil, ErrUnreadable
	}
	return key, nil
}

func bytesBlob(b []byte) windows.DataBlob {
	if len(b) == 0 {
		return windows.DataBlob{}
	}
	return windows.DataBlob{Size: uint32(len(b)), Data: &b[0]}
}
