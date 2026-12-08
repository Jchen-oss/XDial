"""Instrument only spike-generated DNS messages at the upstream socket boundary."""
import json
import sys
from pathlib import Path

source, overlay = map(Path, sys.argv[1:])
code = source.read_text().replace('import (', '''/*
#cgo LDFLAGS: -lhilog_ndk.z
#include <hilog/log.h>
#include <stdlib.h>
static void dns_trace(char *s) { OH_LOG_Print(LOG_APP, LOG_INFO, 0x5844, "XDialDNS", "%{public}s", s); }
*/
import "C"
import (
    "fmt"
    "strings"
    "unsafe"''', 1)
code = code.replace('C "github.com/sagernet/sing-box/constant"', 'boxconst "github.com/sagernet/sing-box/constant"').replace('C.DNSTypeUDP', 'boxconst.DNSTypeUDP')
anchor = 'func (t *UDPTransport) writeQuery('
code = code.replace(anchor, '''func traceWire(direction string, conn net.Conn, msg *mDNS.Msg, wire []byte, err error) {
    if len(msg.Question) != 1 || !strings.HasPrefix(msg.Question[0].Name, "xdprobe-") || !strings.HasSuffix(msg.Question[0].Name, ".badssl.com.") { return }
    s := C.CString(fmt.Sprintf("%s %s -> peer=%s q=%s id=%d err=%v wire=%x",direction,conn.LocalAddr(),conn.RemoteAddr(),msg.Question[0].Name,msg.Id,err,wire))
    defer C.free(unsafe.Pointer(s)); C.dns_trace(s)
}
''' + anchor)
old = 'return common.Error(conn.Write(rawMessage))'
assert code.count(old) == 1
code = code.replace(old, '''n, err := conn.Write(rawMessage)
    traceWire("write", conn, &exMessage, rawMessage[:n], err)
    return common.Error(n, err)''')
code = code.replace('return &message, nil', 'traceWire("read", conn, &message, buffer.Bytes(), nil); return &message, nil')
dest = overlay / 'dns_trace_udp.go'
dest.write_text(code)
manifest = overlay / 'overlay.json'
data = json.loads(manifest.read_text()); data['Replace'][str(source)] = str(dest); manifest.write_text(json.dumps(data))
