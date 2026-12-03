//go:build linux && !android

package linuxingress

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"golang.org/x/sys/unix"
)

const Version = 1

// MaxFrame is the whole JSON object, including version, id and any extra
// fields. Checking only the name would accept an oversized outer message.
const MaxFrame = 1024

const socketName = "xdial-nss.sock"
const maxName = 255
const maxConns = 32

var ErrSystemPath = errors.New("nss ingress refuses a system path")

// Query is one NSS lookup request. Caller identity is not a field: a client
// that adds uid, pid or gid is rejected.
type Query struct {
	Version int    `json:"version"`
	ID      uint64 `json:"id"`
	Name    string `json:"name"`
	Family  string `json:"family"`
}

// Receipt reports that the kernel caller was recorded. It never carries an
// address. sing-box still owns DNS, routing and forwarding.
type Receipt struct {
	Version int    `json:"version"`
	ID      uint64 `json:"id"`
	Code    string `json:"code"`
}

// Caller is the kernel identity of the process that both connected and sent
// this message. It is not a stable process handle and must not be used to
// open /proc after the message returns.
type Caller struct {
	UID uint32
	GID uint32
	PID int32
}

// QueryHandler records a kernel caller. It must not resolve the name or
// select a scenario. The only accepted results are attributed and
// resolution_not_delegated.
type QueryHandler func(context.Context, Caller, Query) string

type Front struct {
	listener *net.UnixListener
	path     string
	dirfd    int
	handler  QueryHandler
	ctx      context.Context
	cancel   context.CancelFunc
	mu       sync.Mutex
	conns    map[*net.UnixConn]bool
	wg       sync.WaitGroup
}

// Listen binds socketName inside dir. dir must be an absolute private
// directory owned by this process. System paths, symlinks and directories
// writable by others are refused. An existing socket is left untouched.
func Listen(dir string, handler QueryHandler) (*Front, error) {
	clean := filepath.Clean(dir)
	if !filepath.IsAbs(clean) || clean == string(filepath.Separator) {
		return nil, ErrSystemPath
	}
	if systemPath(clean) {
		return nil, ErrSystemPath
	}
	fd, err := unix.Open(clean, unix.O_RDONLY|unix.O_DIRECTORY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0)
	if err != nil {
		if errors.Is(err, unix.ELOOP) {
			return nil, ErrSystemPath
		}
		return nil, err
	}
	ok := false
	defer func() {
		if !ok {
			unix.Close(fd)
		}
	}()
	var st unix.Stat_t
	if err = unix.Fstat(fd, &st); err != nil {
		return nil, err
	}
	if st.Mode&unix.S_IFMT != unix.S_IFDIR || st.Mode&0022 != 0 || st.Uid != uint32(os.Geteuid()) {
		return nil, ErrSystemPath
	}
	real, err := os.Readlink("/proc/self/fd/" + itoa(fd))
	if err != nil {
		return nil, err
	}
	real = filepath.Clean(real)
	if systemPath(real) {
		return nil, ErrSystemPath
	}
	socketPath := filepath.Join(real, socketName)
	if _, err = os.Lstat(socketPath); !os.IsNotExist(err) {
		return nil, errors.New("nss ingress socket already exists")
	}
	// Bind through the nofollow directory fd so a parent swap cannot redirect
	// the new socket onto a system path.
	bindPath := "/proc/self/fd/" + itoa(fd) + "/" + socketName
	l, err := net.ListenUnix("unixpacket", &net.UnixAddr{Name: bindPath, Net: "unixpacket"})
	if err != nil {
		return nil, err
	}
	l.SetUnlinkOnClose(false)
	if err = os.Chmod(socketPath, 0660); err != nil {
		l.Close()
		os.Remove(socketPath)
		return nil, err
	}
	raw, err := l.SyscallConn()
	if err == nil {
		var inner error
		err = raw.Control(func(sfd uintptr) {
			inner = unix.SetsockoptInt(int(sfd), unix.SOL_SOCKET, unix.SO_PASSCRED, 1)
		})
		err = errors.Join(err, inner)
	}
	if err != nil {
		l.Close()
		os.Remove(socketPath)
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	f := &Front{listener: l, path: socketPath, dirfd: fd, handler: handler, ctx: ctx, cancel: cancel, conns: map[*net.UnixConn]bool{}}
	ok = true
	f.wg.Add(1)
	go f.accept()
	return f, nil
}

func (f *Front) Path() string { return f.path }

func (f *Front) Close() error {
	f.cancel()
	err := f.listener.Close()
	if f.path != "" {
		if e := os.Remove(f.path); e != nil && !os.IsNotExist(e) && err == nil {
			err = e
		}
	}
	f.mu.Lock()
	for c := range f.conns {
		c.Close()
	}
	f.mu.Unlock()
	if f.dirfd >= 0 {
		unix.Close(f.dirfd)
		f.dirfd = -1
	}
	f.wg.Wait()
	return err
}

func (f *Front) accept() {
	defer f.wg.Done()
	for {
		c, err := f.listener.AcceptUnix()
		if err != nil {
			return
		}
		if err = passCred(c); err != nil {
			c.Close()
			continue
		}
		f.mu.Lock()
		if f.ctx.Err() != nil || len(f.conns) >= maxConns {
			f.mu.Unlock()
			c.Close()
			continue
		}
		f.conns[c] = true
		f.wg.Add(1)
		f.mu.Unlock()
		go f.serve(c)
	}
}

func (f *Front) serve(c *net.UnixConn) {
	defer f.wg.Done()
	defer func() {
		c.Close()
		f.mu.Lock()
		delete(f.conns, c)
		f.mu.Unlock()
	}()
	var last uint64
	for {
		_ = c.SetDeadline(time.Now().Add(5 * time.Second))
		caller, query, err := readQuery(c)
		if err != nil {
			return
		}
		if query.Version != Version || query.ID == 0 || query.ID <= last || !validQuery(query) {
			_ = writeReceipt(c, Receipt{Version: Version, ID: query.ID, Code: "rejected"})
			return
		}
		last = query.ID
		code := "resolution_not_delegated"
		if f.handler != nil {
			ctx, cancel := context.WithTimeout(f.ctx, 5*time.Second)
			code = f.handler(ctx, caller, query)
			cancel()
		}
		if code != "attributed" && code != "resolution_not_delegated" {
			code = "rejected"
		}
		if err = writeReceipt(c, Receipt{Version: Version, ID: query.ID, Code: code}); err != nil {
			return
		}
		if code == "rejected" {
			return
		}
	}
}

func validQuery(q Query) bool {
	if q.Family != "inet" && q.Family != "inet6" && q.Family != "unspec" {
		return false
	}
	if q.Name == "" || len(q.Name) > maxName || strings.IndexByte(q.Name, 0) >= 0 {
		return false
	}
	for _, r := range q.Name {
		if r == '\n' || r == '\r' {
			return false
		}
	}
	return true
}

func readQuery(c *net.UnixConn) (Caller, Query, error) {
	var query Query
	body := make([]byte, MaxFrame+5)
	oob := make([]byte, unix.CmsgSpace(unix.SizeofUcred)+unix.CmsgSpace(256))
	n, on, flags, _, err := c.ReadMsgUnix(body, oob)
	if err != nil {
		return Caller{}, query, err
	}
	if flags&(unix.MSG_TRUNC|unix.MSG_CTRUNC) != 0 || n < 4 {
		return Caller{}, query, errors.New("nss ingress frame rejected")
	}
	msgs, err := unix.ParseSocketControlMessage(oob[:on])
	if err != nil {
		return Caller{}, query, err
	}
	var cred *unix.Ucred
	for _, m := range msgs {
		if m.Header.Level == unix.SOL_SOCKET && m.Header.Type == unix.SCM_RIGHTS {
			fds, _ := unix.ParseUnixRights(&m)
			for _, fd := range fds {
				unix.Close(fd)
			}
			return Caller{}, query, errors.New("nss ingress frame rejected")
		}
		if m.Header.Level != unix.SOL_SOCKET || m.Header.Type != unix.SCM_CREDENTIALS || cred != nil {
			return Caller{}, query, errors.New("nss ingress frame rejected")
		}
		cred, err = unix.ParseUnixCredentials(&m)
		if err != nil {
			return Caller{}, query, err
		}
	}
	peer, err := peerCred(c)
	if err != nil || matchCaller(peer, cred) != nil {
		return Caller{}, query, errors.New("kernel caller mismatch")
	}
	size := binary.BigEndian.Uint32(body[:4])
	if size == 0 || size > MaxFrame || int(size) != n-4 {
		return Caller{}, query, errors.New("nss ingress frame rejected")
	}
	dec := json.NewDecoder(bytes.NewReader(body[4 : 4+size]))
	dec.DisallowUnknownFields()
	if err = dec.Decode(&query); err != nil {
		return Caller{}, query, errors.New("nss ingress frame rejected")
	}
	if err = dec.Decode(new(any)); err != io.EOF {
		return Caller{}, query, errors.New("nss ingress frame rejected")
	}
	return Caller{UID: peer.Uid, GID: peer.Gid, PID: peer.Pid}, query, nil
}

func matchCaller(peer, msg *unix.Ucred) error {
	if peer == nil || msg == nil || peer.Pid <= 0 || msg.Pid <= 0 {
		return errors.New("missing kernel caller")
	}
	if peer.Uid != msg.Uid || peer.Gid != msg.Gid || peer.Pid != msg.Pid {
		return errors.New("kernel caller mismatch")
	}
	return nil
}

func writeReceipt(c *net.UnixConn, receipt Receipt) error {
	b, err := json.Marshal(receipt)
	if err != nil || len(b) == 0 || len(b) > MaxFrame {
		return errors.New("nss ingress frame rejected")
	}
	var frame [4]byte
	binary.BigEndian.PutUint32(frame[:], uint32(len(b)))
	n, _, err := c.WriteMsgUnix(append(frame[:], b...), nil, nil)
	if err == nil && n != 4+len(b) {
		err = io.ErrShortWrite
	}
	return err
}

// Call sends one query. It does not put a caller identity in the payload.
func Call(ctx context.Context, socketPath string, query Query) (Receipt, error) {
	var receipt Receipt
	conn, err := (&net.Dialer{}).DialContext(ctx, "unixpacket", socketPath)
	if err != nil {
		return receipt, err
	}
	c := conn.(*net.UnixConn)
	defer c.Close()
	if err = passCred(c); err != nil {
		return receipt, err
	}
	deadline, ok := ctx.Deadline()
	if !ok || time.Until(deadline) > 5*time.Second {
		deadline = time.Now().Add(5 * time.Second)
	}
	if err = c.SetDeadline(deadline); err != nil {
		return receipt, err
	}
	if err = writeQuery(c, query); err != nil {
		return receipt, err
	}
	return readReceipt(c)
}

func writeQuery(c *net.UnixConn, query Query) error {
	b, err := json.Marshal(query)
	if err != nil || len(b) == 0 || len(b) > MaxFrame {
		return errors.New("nss ingress frame rejected")
	}
	var frame [4]byte
	binary.BigEndian.PutUint32(frame[:], uint32(len(b)))
	n, _, err := c.WriteMsgUnix(append(frame[:], b...), nil, nil)
	if err == nil && n != 4+len(b) {
		err = io.ErrShortWrite
	}
	return err
}

func readReceipt(c *net.UnixConn) (Receipt, error) {
	var receipt Receipt
	body := make([]byte, MaxFrame+5)
	oob := make([]byte, unix.CmsgSpace(unix.SizeofUcred)+unix.CmsgSpace(256))
	n, on, flags, _, err := c.ReadMsgUnix(body, oob)
	if err != nil {
		return receipt, err
	}
	if flags&(unix.MSG_TRUNC|unix.MSG_CTRUNC) != 0 || n < 4 {
		return receipt, errors.New("nss ingress frame rejected")
	}
	if msgs, err := unix.ParseSocketControlMessage(oob[:on]); err != nil {
		return receipt, err
	} else {
		for _, m := range msgs {
			if m.Header.Level == unix.SOL_SOCKET && m.Header.Type == unix.SCM_RIGHTS {
				fds, _ := unix.ParseUnixRights(&m)
				for _, fd := range fds {
					unix.Close(fd)
				}
				return receipt, errors.New("nss ingress frame rejected")
			}
		}
	}
	size := binary.BigEndian.Uint32(body[:4])
	if size == 0 || size > MaxFrame || int(size) != n-4 {
		return receipt, errors.New("nss ingress frame rejected")
	}
	dec := json.NewDecoder(bytes.NewReader(body[4 : 4+size]))
	dec.DisallowUnknownFields()
	if err = dec.Decode(&receipt); err != nil {
		return receipt, errors.New("nss ingress frame rejected")
	}
	if receipt.Version != Version || (receipt.Code != "attributed" && receipt.Code != "resolution_not_delegated" && receipt.Code != "rejected") {
		return receipt, errors.New("nss ingress frame rejected")
	}
	return receipt, nil
}

func passCred(c *net.UnixConn) error {
	raw, err := c.SyscallConn()
	if err != nil {
		return err
	}
	var inner error
	err = raw.Control(func(fd uintptr) {
		inner = unix.SetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_PASSCRED, 1)
	})
	return errors.Join(err, inner)
}

func peerCred(c *net.UnixConn) (*unix.Ucred, error) {
	raw, err := c.SyscallConn()
	if err != nil {
		return nil, err
	}
	var cred *unix.Ucred
	var inner error
	err = raw.Control(func(fd uintptr) {
		cred, inner = unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED)
	})
	return cred, errors.Join(err, inner)
}

func systemPath(p string) bool {
	p = filepath.Clean(p)
	for _, denied := range []string{"/run/systemd", "/etc", "/usr", "/proc", "/sys", "/run/nscd", "/dev", "/boot"} {
		if p == denied || strings.HasPrefix(p, denied+"/") {
			return true
		}
	}
	return false
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var b [16]byte
	i := len(b)
	for n > 0 {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
	}
	return string(b[i:])
}
