//go:build linux && !android

package linuxdesktop

import (
	"context"
	"errors"
	"time"

	"github.com/godbus/dbus/v5"
)

const secretService = "org.freedesktop.secrets"
const secretPath = dbus.ObjectPath("/org/freedesktop/secrets")
const secretSchema = "com.xd.xdial.configuration"
const secretAccount = "profile-library-key-v1"

var (
	errSecretMissing     = errors.New("secret missing")
	errSecretUnavailable = errors.New("secret service unavailable")
)

type itemSecret struct {
	Session     dbus.ObjectPath
	Parameters  []byte
	Value       []byte
	ContentType string
}

func secretAttributes() map[string]string {
	return map[string]string{"xdg:schema": secretSchema, "account": secretAccount}
}

func loadDurableKey() ([]byte, error) {
	return withSecret(func(ctx context.Context, conn *dbus.Conn, session dbus.ObjectPath) ([]byte, error) {
		items, err := searchSecrets(ctx, conn)
		if err != nil {
			return nil, err
		}
		if len(items) == 0 {
			return nil, errSecretMissing
		}
		return readSecret(ctx, conn, session, items)
	})
}

func storeDurableKey(key []byte) ([]byte, error) {
	if len(key) != 32 {
		return nil, ErrUnreadable
	}
	return withSecret(func(ctx context.Context, conn *dbus.Conn, session dbus.ObjectPath) ([]byte, error) {
		items, err := searchSecrets(ctx, conn)
		if err != nil {
			return nil, err
		}
		if len(items) > 0 {
			return readSecret(ctx, conn, session, items)
		}
		collection, err := defaultCollection(ctx, conn)
		if err != nil {
			return nil, err
		}
		props := map[string]dbus.Variant{
			"org.freedesktop.Secret.Item.Label":      dbus.MakeVariant("XDial profile library key"),
			"org.freedesktop.Secret.Item.Attributes": dbus.MakeVariant(secretAttributes()),
		}
		secret := itemSecret{Session: session, Parameters: []byte{}, Value: append([]byte(nil), key...), ContentType: "application/octet-stream"}
		var item, prompt dbus.ObjectPath
		err = conn.Object(secretService, collection).CallWithContext(ctx, "org.freedesktop.Secret.Collection.CreateItem", 0, props, secret, false).Store(&item, &prompt)
		if err != nil || prompt != "/" || item == "/" || item == "" {
			return nil, errSecretUnavailable
		}
		stored, err := readSecret(ctx, conn, session, []dbus.ObjectPath{item})
		if err != nil {
			return nil, err
		}
		return stored, nil
	})
}

func withSecret(fn func(context.Context, *dbus.Conn, dbus.ObjectPath) ([]byte, error)) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	conn, err := dbus.ConnectSessionBus(dbus.WithContext(ctx))
	if err != nil {
		return nil, errSecretUnavailable
	}
	defer conn.Close()
	var output dbus.Variant
	var session dbus.ObjectPath
	err = conn.Object(secretService, secretPath).CallWithContext(ctx, "org.freedesktop.Secret.Service.OpenSession", 0, "plain", dbus.MakeVariant("")).Store(&output, &session)
	if err != nil || session == "/" || session == "" {
		return nil, errSecretUnavailable
	}
	defer conn.Object(secretService, session).Call("org.freedesktop.Secret.Session.Close", 0)
	return fn(ctx, conn, session)
}

func defaultCollection(ctx context.Context, conn *dbus.Conn) (dbus.ObjectPath, error) {
	var collection dbus.ObjectPath
	err := conn.Object(secretService, secretPath).CallWithContext(ctx, "org.freedesktop.Secret.Service.ReadAlias", 0, "default").Store(&collection)
	if err != nil || collection == "/" || collection == "" {
		return "", errSecretUnavailable
	}
	return collection, nil
}

func searchSecrets(ctx context.Context, conn *dbus.Conn) ([]dbus.ObjectPath, error) {
	var unlocked, locked []dbus.ObjectPath
	err := conn.Object(secretService, secretPath).CallWithContext(ctx, "org.freedesktop.Secret.Service.SearchItems", 0, secretAttributes()).Store(&unlocked, &locked)
	if err != nil {
		return nil, errSecretUnavailable
	}
	if len(locked) != 0 {
		return nil, errSecretUnavailable
	}
	return unlocked, nil
}

func readSecret(ctx context.Context, conn *dbus.Conn, session dbus.ObjectPath, items []dbus.ObjectPath) ([]byte, error) {
	var secrets map[dbus.ObjectPath]itemSecret
	err := conn.Object(secretService, secretPath).CallWithContext(ctx, "org.freedesktop.Secret.Service.GetSecrets", 0, items, session).Store(&secrets)
	if err != nil {
		return nil, errSecretUnavailable
	}
	var found []byte
	for _, secret := range secrets {
		if len(secret.Value) != 32 {
			return nil, ErrUnreadable
		}
		if found != nil && string(found) != string(secret.Value) {
			return nil, ErrUnreadable
		}
		found = append([]byte(nil), secret.Value...)
	}
	if found == nil {
		return nil, errSecretMissing
	}
	return found, nil
}
