//go:build linux && !android

package linuxdesktop

import "testing"

func TestKeyringKeepsTheSameUserKey(t *testing.T) {
	var keys Keyring
	created, err := keys.LoadKey(true)
	if err != nil {
		t.Skip(err)
	}
	again, err := keys.LoadKey(false)
	if err != nil {
		t.Fatal(err)
	}
	if len(again) != 32 || string(again) != string(created) {
		t.Fatal("persistent key changed")
	}
}
