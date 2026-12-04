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

func (k DPAPIKeys) LoadKey(create bool) ([]byte, error) {
	path := filepath.Join(k.Dir, "library.key")
	blob, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		if !create {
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
		if err = os.WriteFile(path, protected, 0o600); err != nil {
			return nil, err
		}
		return key, nil
	}
	if err != nil || len(blob) == 0 {
		return nil, ErrUnreadable
	}
	return unprotectKey(blob)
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
