#!/usr/bin/env bash
# HarmonyOS feasibility spike: build the XDial Go core for OHOS arm64.
#   bash harmony/spike/build-core.sh [so|test]
# Outputs to build/harmony (ignored). Uses GOOS=android so the core keeps its
# Android socket-protection path, with OHOS clang/musl and three shims:
#   - liblog.so  (Go's android runtime/cgo links -llog)
#   - jni.h      (sing-box android cert store compiles JNI; VM is never set)
#   - runtime overlay: g lives at TP+0 instead of the Bionic TLS slot
set -euo pipefail
cd "$(dirname "$0")/../.."
mode="${1:-so}"
DEVECO="${DEVECO:-/Applications/DevEco-Studio.app/Contents}"
L="$DEVECO/sdk/default/openharmony/native/llvm/bin"
OUT="$PWD/build/harmony"; S="$PWD/harmony/native/liblog"
mkdir -p "$OUT/include"
[ -f build/patched-go/xdial.work ] || bash scripts/prepare-patched-go-mod.sh
"$L/aarch64-unknown-linux-ohos-clang" -shared -fPIC -O2 -I"$S/include" -Wl,-soname,liblog.so -o "$OUT/liblog.so" "$S/log.c"
G="$(go env GOROOT)"; O="$OUT/overlay"; mkdir -p "$O"
sed 's#^DATA runtime·tls_g+0(SB)/8, \$16#DATA runtime·tls_g+0(SB)/8, $0#' "$G/src/runtime/tls_arm64.s" > "$O/tls_arm64.s"
grep -q 'tls_g+0(SB)/8, \$0' "$O/tls_arm64.s"
python3 - "$G/src/runtime/cgo/gcc_android.c" "$O/gcc_android.c" <<'PY'
import sys;s=open(sys.argv[1]).read()
old='\terr = pthread_key_create(&k, nil);'
assert old in s
new='\t// HarmonyOS (musl): Go stores g at TP+0 (see tls_arm64.s overlay).\n\tif (*tlsg == 0) {\n\t\treturn;\n\t}\n'+old
open(sys.argv[2],'w').write(s.replace(old,new,1))
PY
printf '{"Replace":{"%s":"%s","%s":"%s"}}\n' "$G/src/runtime/tls_arm64.s" "$O/tls_arm64.s" "$G/src/runtime/cgo/gcc_android.c" "$O/gcc_android.c" > "$O/overlay.json"
# A system-owned HarmonyOS TUN can carry packets while denying TUNGETIFF.
# In this fixed-underlay spike, leave the monitor's own interface unknown.
python3 - "$PWD/core/libbox/platform_tun_unix.go" "$O" <<'PYOVERLAY'
import json, pathlib, sys
source, out = map(pathlib.Path, sys.argv[1:])
code = source.read_text().replace('import (', 'import (' + chr(10) + '    "errors"', 1)
lookup = 'name, err = device.Name()'
assert code.count(lookup) == 1
code = code.replace(lookup, lookup + """
        if errors.Is(err, syscall.EPERM) || errors.Is(err, syscall.EACCES) {
            return wrapTunWithDiagnostics(device, p), nil
        }""")
replacement = out / source.name
replacement.write_text(code)
manifest = out / 'overlay.json'
data = json.loads(manifest.read_text())
data['Replace'][str(source)] = str(replacement)
generator = source.parents[1] / "config/generator.go"
mtu_field = '"mtu":     9000'
assert generator.read_text().count(mtu_field) == 1
adjusted = out / "generator.go"
adjusted.write_text(generator.read_text().replace(mtu_field, '"mtu":     1500'))
data['Replace'][str(generator)] = str(adjusted)
manifest.write_text(json.dumps(data))
PYOVERLAY
export GOWORK="$PWD/build/patched-go/xdial.work" GOFLAGS= CGO_ENABLED=1 GOOS=android GOARCH=arm64
# Mark only the external TUN as a packet device; other gVisor endpoints still probe.
gvisor=$(go list -m -f '{{.Dir}}' github.com/sagernet/gvisor)
singtun=$(go list -m -f '{{.Dir}}' github.com/sagernet/sing-tun)
# Go forbids overlays inside its shared module cache. Use private module copies.
module_copy() {
  local name dest
  name=$(basename "$1" | tr @ -)
  dest="$OUT/$name"
  [ -d "$dest" ] || cp -R "$1" "$dest"
  echo "$dest"
}
gvisor=$(module_copy "$gvisor")
singtun=$(module_copy "$singtun")
work="${GOWORK%.work}-harmony.work"
cp "$GOWORK" "$work"
export GOWORK="$work"
go work edit -replace "github.com/sagernet/gvisor=$gvisor" -replace "github.com/sagernet/sing-tun=$singtun"
python3 - "$O" "$gvisor/pkg/tcpip/link/fdbased/endpoint.go" "$singtun/tun_linux_gvisor.go" <<'PYFD'
import json, pathlib, sys
out, endpoint, native = map(pathlib.Path, sys.argv[1:])
manifest = out / 'overlay.json'
mapping = json.loads(manifest.read_text())
def overlay(path, edits):
    code = path.read_text()
    for old, new, count in edits:
        assert code.count(old) == count, (path, old)
        code = code.replace(old, new)
    dest = out / path.name
    dest.write_text(code)
    mapping['Replace'][str(path)] = str(dest)
overlay(endpoint, [('type Options struct {', 'type Options struct {' + chr(10) + '    KnownPacketDevice bool', 1),
                   ('isSocket, err := isSocketFD(fd)' + chr(10) + chr(9)*2 + 'if err != nil {', """var isSocket bool
        var err error
        if !opts.KnownPacketDevice {
            isSocket, err = isSocketFD(fd)
        }
        if err != nil {""", 1)])
overlay(native, [('fdbased.New(&fdbased.Options{', 'fdbased.New(&fdbased.Options{' + chr(10) + '            KnownPacketDevice: t.options.FileDescriptor > 0,', 2)])
manifest.write_text(json.dumps(mapping))
PYFD
export CC="$L/aarch64-unknown-linux-ohos-clang" CGO_CFLAGS="-I$S/include -I$PWD/harmony/spike/include" CGO_LDFLAGS="-L$OUT"
TAGS=with_gvisor,with_utls,mobile_no_tailscale,http2legacy,netgo,osusergo
python3 harmony/spike/dns-trace-overlay.py "$PWD/build/patched-go/sing-box/dns/transport/udp.go" "$O"
if [ "$mode" = test ]; then
  go test -c -trimpath -overlay "$O/overlay.json" -tags "$TAGS" -o "$OUT/libbox.test" ./core/libbox
else
  go build -buildmode=c-shared -trimpath -buildvcs=false -overlay "$O/overlay.json" \
    -ldflags="-s -w -extldflags=-Wl,-soname,libxdialcore.so" -tags "$TAGS" \
    -o "$OUT/libxdialcore.so" ./harmony/spike/ohoscore
  echo "tls_relocs=$("$L/llvm-readelf" -r "$OUT/libxdialcore.so" | grep -c TLS || true)"
fi
