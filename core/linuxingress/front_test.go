//go:build linux && !android

package linuxingress

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

func privateDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "xdial-nss-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return dir
}

func TestFrontAttributesKernelCaller(t *testing.T) {
	nss := nsswitchSnapshot(t)
	dir := privateDir(t)
	var calls atomic.Int32
	var got Caller
	front, err := Listen(dir, func(_ context.Context, caller Caller, query Query) string {
		calls.Add(1)
		got = caller
		if query.Name != "example.com" || query.Family != "unspec" {
			t.Errorf("query = %+v", query)
		}
		return "attributed"
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { front.Close() })
	if !strings.HasPrefix(front.Path(), dir+"/") || !strings.HasSuffix(front.Path(), socketName) {
		t.Fatal(front.Path())
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	receipt, err := Call(ctx, front.Path(), Query{Version: Version, ID: 1, Name: "example.com", Family: "unspec"})
	if err != nil {
		t.Fatal(err)
	}
	if receipt.Code != "attributed" || receipt.ID != 1 {
		t.Fatal(receipt)
	}
	if calls.Load() != 1 || got.UID != uint32(os.Geteuid()) || got.GID != uint32(os.Getegid()) || got.PID != int32(os.Getpid()) {
		t.Fatalf("caller %+v calls %d", got, calls.Load())
	}
	nilFront, err := Listen(privateDir(t), nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { nilFront.Close() })
	receipt, err = Call(ctx, nilFront.Path(), Query{Version: Version, ID: 1, Name: "example.com", Family: "inet"})
	if err != nil || receipt.Code != "resolution_not_delegated" {
		t.Fatal(receipt, err)
	}
	nss.expectUnchanged(t)
}

func TestFrontRejectsSelfReportedIdentity(t *testing.T) {
	var calls atomic.Int32
	front, err := Listen(privateDir(t), func(context.Context, Caller, Query) string {
		calls.Add(1)
		return "attributed"
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { front.Close() })
	payload, _ := json.Marshal(map[string]any{
		"version": Version, "id": 1, "name": "example.com", "family": "unspec", "uid": 0, "pid": 1,
	})
	if err = writeRaw(front.Path(), payload); err == nil {
		t.Fatal("accepted a payload identity")
	}
	if calls.Load() != 0 {
		t.Fatal("handler saw a self-reported identity")
	}
	forged := &unix.Ucred{Pid: 1, Uid: 0, Gid: 0}
	err = writeRawCred(front.Path(), []byte(`{"version":1,"id":1,"name":"example.com","family":"unspec"}`), forged)
	if err == nil {
		t.Fatal("accepted forged credentials")
	}
	if calls.Load() != 0 {
		t.Fatal("handler saw forged credentials")
	}
}

func TestFrontRejectsOversizedOuterFrame(t *testing.T) {
	var calls atomic.Int32
	front, err := Listen(privateDir(t), func(context.Context, Caller, Query) string {
		calls.Add(1)
		return "attributed"
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { front.Close() })
	inner := []byte(`{"version":1,"id":1,"name":"a","family":"unspec","pad":"` + strings.Repeat("x", MaxFrame) + `"}`)
	if len(inner) <= MaxFrame {
		t.Fatal(len(inner))
	}
	if err = writeRaw(front.Path(), inner); err == nil {
		t.Fatal("accepted an outer frame above MaxFrame")
	}
	longName := strings.Repeat("a", maxName+1)
	payload, _ := json.Marshal(Query{Version: Version, ID: 1, Name: longName, Family: "unspec"})
	if len(payload) > MaxFrame {
		t.Fatal("name fixture should fit so the name bound is what rejects it")
	}
	if err = writeRaw(front.Path(), payload); err == nil {
		t.Fatal("accepted an overlong name")
	}
	if calls.Load() != 0 {
		t.Fatal(calls.Load())
	}
}

func TestFrontRefusesSystemPaths(t *testing.T) {
	nss := nsswitchSnapshot(t)
	for _, dir := range []string{"/run/systemd", "/run/systemd/resolve", "/etc", "/usr", "/proc", "/sys", "/run/nscd", "/dev", "/boot", "relative", "/"} {
		before := socketExists(filepath.Join(dir, socketName))
		_, err := Listen(dir, nil)
		if !errors.Is(err, ErrSystemPath) {
			t.Fatalf("%s: %v", dir, err)
		}
		if !before && socketExists(filepath.Join(dir, socketName)) {
			t.Fatalf("created %s", filepath.Join(dir, socketName))
		}
	}
	link := filepath.Join(t.TempDir(), "etc")
	if err := os.Symlink("/etc", link); err != nil {
		t.Fatal(err)
	}
	if _, err := Listen(link, nil); err == nil {
		t.Fatal("followed a symlink to /etc")
	}
	if socketExists("/etc/" + socketName) {
		t.Fatal("created a socket in /etc")
	}
	writable := t.TempDir()
	if err := os.Chmod(writable, 0777); err != nil {
		t.Fatal(err)
	}
	if _, err := Listen(writable, nil); err == nil {
		t.Fatal("bound a directory writable by others")
	}
	nss.expectUnchanged(t)
}

func TestInheritedSocketCannotBorrowCaller(t *testing.T) {
	if os.Getenv("XDIAL_NSS_INHERIT") == "1" {
		f := os.NewFile(3, "inherited")
		conn, err := net.FileConn(f)
		if err != nil {
			os.Exit(2)
		}
		c := conn.(*net.UnixConn)
		_ = passCred(c)
		_ = writeQuery(c, Query{Version: Version, ID: 1, Name: "borrowed.example", Family: "unspec"})
		_, _ = readReceipt(c, 1)
		os.Exit(0)
	}
	var calls atomic.Int32
	front, err := Listen(privateDir(t), func(context.Context, Caller, Query) string {
		calls.Add(1)
		return "attributed"
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { front.Close() })
	conn, err := net.DialUnix("unixpacket", nil, &net.UnixAddr{Name: front.Path(), Net: "unixpacket"})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	raw, err := conn.SyscallConn()
	if err != nil {
		t.Fatal(err)
	}
	var dup int
	var dupErr error
	if err = raw.Control(func(fd uintptr) { dup, dupErr = unix.Dup(int(fd)) }); err != nil || dupErr != nil {
		t.Fatal(err, dupErr)
	}
	file := os.NewFile(uintptr(dup), "inherited")
	defer file.Close()
	cmd := exec.Command(os.Args[0], "-test.run=^TestInheritedSocketCannotBorrowCaller$", "-test.count=1")
	cmd.Env = append(os.Environ(), "XDIAL_NSS_INHERIT=1")
	cmd.ExtraFiles = []*os.File{file}
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%v %s", err, out)
	}
	if calls.Load() != 0 {
		t.Fatal("inherited socket borrowed the connector identity")
	}
}

func TestCallerMismatchIsRejected(t *testing.T) {
	peer := &unix.Ucred{Pid: 10, Uid: 20, Gid: 30}
	if err := matchCaller(peer, &unix.Ucred{Pid: 10, Uid: 20, Gid: 30}); err != nil {
		t.Fatal(err)
	}
	for _, msg := range []*unix.Ucred{
		nil,
		{Pid: 0, Uid: 20, Gid: 30},
		{Pid: 11, Uid: 20, Gid: 30},
		{Pid: 10, Uid: 0, Gid: 30},
		{Pid: 10, Uid: 20, Gid: 0},
	} {
		if err := matchCaller(peer, msg); err == nil {
			t.Fatalf("accepted %+v", msg)
		}
	}
}

type nssSnap struct{ body []byte }

func nsswitchSnapshot(t *testing.T) nssSnap {
	t.Helper()
	body, err := os.ReadFile("/etc/nsswitch.conf")
	if err != nil {
		t.Fatal(err)
	}
	return nssSnap{body}
}

func (s nssSnap) expectUnchanged(t *testing.T) {
	t.Helper()
	body, err := os.ReadFile("/etc/nsswitch.conf")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(s.body, body) {
		t.Fatal("rewrote /etc/nsswitch.conf")
	}
}

func socketExists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

func writeRaw(path string, payload []byte) error {
	return writeRawCred(path, payload, nil)
}

func writeRawCred(path string, payload []byte, cred *unix.Ucred) error {
	conn, err := net.DialUnix("unixpacket", nil, &net.UnixAddr{Name: path, Net: "unixpacket"})
	if err != nil {
		return err
	}
	defer conn.Close()
	if err = passCred(conn); err != nil {
		return err
	}
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	var frame [4]byte
	binary.BigEndian.PutUint32(frame[:], uint32(len(payload)))
	var oob []byte
	if cred != nil {
		oob = unix.UnixCredentials(cred)
	}
	if _, _, err = conn.WriteMsgUnix(append(frame[:], payload...), oob, nil); err != nil {
		return err
	}
	receipt, err := readReceipt(conn, 1)
	if err != nil {
		return err
	}
	if receipt.Code == "rejected" {
		return errors.New("rejected")
	}
	return nil
}

func TestMalformedFrameDoesNotLeakDescriptors(t *testing.T) {
	front, err := Listen(privateDir(t), func(context.Context, Caller, Query) string {
		t.Error("handler saw a malformed frame")
		return "attributed"
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { front.Close() })
	before := openFDCount()
	for i := 0; i < 32; i++ {
		if err = sendRights(front.Path(), []byte{0}); err != nil {
			t.Fatal(err)
		}
		if err = sendRights(front.Path(), bytes.Repeat([]byte{0xab}, MaxFrame+64)); err != nil {
			t.Fatal(err)
		}
	}
	time.Sleep(50 * time.Millisecond)
	after := openFDCount()
	if after > before+8 {
		t.Fatalf("descriptor leak: %d -> %d", before, after)
	}
}

func TestCloseUnlinksPinnedDirectory(t *testing.T) {
	parent := privateDir(t)
	dir := filepath.Join(parent, "live")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	front, err := Listen(dir, nil)
	if err != nil {
		t.Fatal(err)
	}
	old := filepath.Join(parent, "old")
	if err = os.Rename(dir, old); err != nil {
		t.Fatal(err)
	}
	if err = os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	planted := filepath.Join(dir, socketName)
	if err = os.WriteFile(planted, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	if err = front.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err = os.Lstat(planted); err != nil {
		t.Fatal("removed the replacement socket", err)
	}
	if _, err = os.Lstat(filepath.Join(old, socketName)); !os.IsNotExist(err) {
		t.Fatal("left the original socket", err)
	}
}

func TestCallReturnsWhenCanceled(t *testing.T) {
	dir := privateDir(t)
	path := filepath.Join(dir, "stall.sock")
	l, err := net.ListenUnix("unixpacket", &net.UnixAddr{Name: path, Net: "unixpacket"})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go func() {
		c, err := l.Accept()
		if err == nil {
			time.Sleep(10 * time.Second)
			c.Close()
		}
	}()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		_, err := Call(ctx, path, Query{Version: Version, ID: 1, Name: "example.com", Family: "unspec"})
		done <- err
	}()
	time.Sleep(50 * time.Millisecond)
	cancel()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("cancel returned a receipt")
		}
	case <-time.After(time.Second):
		t.Fatal("cancel left Call waiting")
	}
}

func TestReceiptMustMatchRequest(t *testing.T) {
	for _, body := range []string{
		`{"version":1,"id":9,"code":"attributed"}`,
		`{"version":1,"id":1,"code":"attributed"}{"version":1}`,
	} {
		path := serveOne(t, body)
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		_, err := Call(ctx, path, Query{Version: Version, ID: 1, Name: "example.com", Family: "unspec"})
		cancel()
		if err == nil {
			t.Fatalf("accepted %s", body)
		}
	}
}

func TestCallerCredUsesEffectiveIDs(t *testing.T) {
	cred := callerCred()
	if cred.Uid != uint32(os.Geteuid()) || cred.Gid != uint32(os.Getegid()) || cred.Pid != int32(os.Getpid()) {
		t.Fatal(cred)
	}
}

func openFDCount() int {
	entries, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		return 0
	}
	return len(entries)
}

func sendRights(path string, payload []byte) error {
	conn, err := net.DialUnix("unixpacket", nil, &net.UnixAddr{Name: path, Net: "unixpacket"})
	if err != nil {
		return err
	}
	defer conn.Close()
	r, w, err := os.Pipe()
	if err != nil {
		return err
	}
	defer r.Close()
	defer w.Close()
	_ = conn.SetDeadline(time.Now().Add(time.Second))
	_, _, err = conn.WriteMsgUnix(payload, unix.UnixRights(int(r.Fd())), nil)
	time.Sleep(10 * time.Millisecond)
	return err
}

func serveOne(t *testing.T, body string) string {
	t.Helper()
	dir := privateDir(t)
	path := filepath.Join(dir, "reply.sock")
	l, err := net.ListenUnix("unixpacket", &net.UnixAddr{Name: path, Net: "unixpacket"})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go func() {
		c, err := l.AcceptUnix()
		if err != nil {
			return
		}
		defer c.Close()
		_ = passCred(c)
		buf := make([]byte, MaxFrame+8)
		oob := make([]byte, controlBuffer)
		_, _, _, _, _ = c.ReadMsgUnix(buf, oob)
		frame := make([]byte, 4+len(body))
		binary.BigEndian.PutUint32(frame[:4], uint32(len(body)))
		copy(frame[4:], body)
		_, _, _ = c.WriteMsgUnix(frame, nil, nil)
	}()
	return path
}

func TestSocketFileModeIgnoresUmask(t *testing.T) {
	for _, mask := range []int{0, 0o022} {
		old := unix.Umask(mask)
		mode, err := listenSocketMode(t)
		unix.Umask(old)
		if err != nil {
			t.Fatal(err)
		}
		if mode != 0o660 {
			t.Fatalf("umask %#o left socket mode %#o", mask, mode)
		}
	}
}

func listenSocketMode(t *testing.T) (uint32, error) {
	t.Helper()
	dir := privateDir(t)
	front, err := Listen(dir, nil)
	if err != nil {
		return 0, err
	}
	defer front.Close()
	fd, err := unix.Open(dir, unix.O_RDONLY|unix.O_DIRECTORY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0)
	if err != nil {
		return 0, err
	}
	defer unix.Close(fd)
	var st unix.Stat_t
	if err = unix.Fstatat(fd, socketName, &st, unix.AT_SYMLINK_NOFOLLOW); err != nil {
		return 0, err
	}
	return st.Mode & 0o777, nil
}
