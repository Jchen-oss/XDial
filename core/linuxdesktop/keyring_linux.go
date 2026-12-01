//go:build linux && !android

package linuxdesktop

import (
	"crypto/rand"
	"errors"
	"os"

	"golang.org/x/sys/unix"
)

// keyDescription matches the macOS keychain service and account so a later
// key import can name the same secret. The key itself stays in the kernel.
const keyDescription = "com.xd.xdial.configuration:profile-library-key-v1"

// ownerKeyPerm lets this user read and write the key and gives the possessor
// the usual keyring rights. Group and other have none.
const ownerKeyPerm = uint32(0x3f3f0000)

// Keyring stores the library key in the calling user's persistent keyring.
type Keyring struct{}

func (Keyring) LoadKey(create bool) ([]byte, error) {
	ring, err := unix.KeyctlInt(unix.KEYCTL_GET_PERSISTENT, os.Getuid(), unix.KEY_SPEC_PROCESS_KEYRING, 0, 0)
	if err != nil {
		return nil, ErrUnreadable
	}
	id, err := unix.KeyctlSearch(ring, "user", keyDescription, ring)
	if err != nil {
		if !create || !notFound(err) {
			return nil, ErrUnreadable
		}
		fresh := make([]byte, 32)
		if _, err = rand.Read(fresh); err != nil {
			return nil, err
		}
		id, err = unix.AddKey("user", keyDescription, fresh, ring)
		if err != nil {
			if !errors.Is(err, unix.EEXIST) {
				return nil, ErrUnreadable
			}
			id, err = unix.KeyctlSearch(ring, "user", keyDescription, ring)
			if err != nil {
				return nil, ErrUnreadable
			}
			return readKey(id)
		}
		if err = unix.KeyctlSetperm(id, ownerKeyPerm); err != nil {
			return nil, ErrUnreadable
		}
		return append([]byte(nil), fresh...), nil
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

func notFound(err error) bool {
	return errors.Is(err, unix.ENOKEY) || errors.Is(err, unix.ENOENT)
}
