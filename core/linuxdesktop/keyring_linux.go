//go:build linux && !android

package linuxdesktop

import (
	"crypto/rand"
	"errors"
	"os"

	"golang.org/x/sys/unix"
)

// keyDescription is the session cache name. The durable copy lives in the
// user secret service, under the same schema and account as the macOS keychain.
const keyDescription = "com.xd.xdial.configuration:profile-library-key-v1"

// ownerKeyPerm lets this user read and write the cached key. Group and other have none.
const ownerKeyPerm = uint32(0x3f3f0000)

// Keyring stores the library key in the user secret service. The kernel
// keyring is only a cache for the current boot; it is not the sole copy.
type Keyring struct{}

func (Keyring) LoadKey(create bool) ([]byte, error) {
	key, err := loadDurableKey()
	switch {
	case err == nil:
		cacheKey(key)
		return key, nil
	case errors.Is(err, errSecretMissing):
		if !create {
			if cached, cerr := loadCachedKey(); cerr == nil {
				if stored, serr := storeDurableKey(cached); serr == nil {
					return stored, nil
				}
			}
			return nil, ErrUnreadable
		}
		if cached, cerr := loadCachedKey(); cerr == nil {
			if stored, serr := storeDurableKey(cached); serr == nil {
				return stored, nil
			}
		}
		fresh := make([]byte, 32)
		if _, rerr := rand.Read(fresh); rerr != nil {
			return nil, rerr
		}
		stored, serr := storeDurableKey(fresh)
		if serr != nil {
			return nil, ErrUnreadable
		}
		cacheKey(stored)
		return stored, nil
	default:
		if !create {
			if cached, cerr := loadCachedKey(); cerr == nil {
				return cached, nil
			}
		}
		return nil, ErrUnreadable
	}
}

func cacheKey(key []byte) {
	if len(key) != 32 {
		return
	}
	ring, err := unix.KeyctlInt(unix.KEYCTL_GET_PERSISTENT, os.Getuid(), unix.KEY_SPEC_PROCESS_KEYRING, 0, 0)
	if err != nil {
		return
	}
	id, err := unix.KeyctlSearch(ring, "user", keyDescription, ring)
	if err == nil {
		_, _ = unix.KeyctlBuffer(unix.KEYCTL_UPDATE, id, key, 0)
		return
	}
	id, err = unix.AddKey("user", keyDescription, key, ring)
	if err == nil {
		_ = unix.KeyctlSetperm(id, ownerKeyPerm)
	}
}

func loadCachedKey() ([]byte, error) {
	ring, err := unix.KeyctlInt(unix.KEYCTL_GET_PERSISTENT, os.Getuid(), unix.KEY_SPEC_PROCESS_KEYRING, 0, 0)
	if err != nil {
		return nil, err
	}
	id, err := unix.KeyctlSearch(ring, "user", keyDescription, ring)
	if err != nil {
		return nil, err
	}
	return readKey(id)
}

func readKey(id int) ([]byte, error) {
	buf := make([]byte, 32)
	n, err := unix.KeyctlBuffer(unix.KEYCTL_READ, id, buf, 0)
	if err != nil || n != 32 {
		return nil, ErrUnreadable
	}
	return buf, nil
}
