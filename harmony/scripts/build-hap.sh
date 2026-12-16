#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
studio=${DEVECO:-/Applications/DevEco-Studio.app/Contents}
export JAVA_HOME="$studio/jbr/Contents/Home" DEVECO_SDK_HOME="$studio/sdk"
export OHOS_SDK="${OHOS_SDK:-$studio/sdk/default/openharmony}"
export PATH="$JAVA_HOME/bin:$studio/tools/node/bin:$studio/tools/ohpm/bin:$studio/tools/hvigor/bin:$PATH"
mode=${1:-app}
out=build/harmony
app=harmony/app
case "$mode" in
    app) ;;
    device|egress|recovery|profile)
        dest="$out/$mode"
        if [[ "$mode" == egress ]]; then dest="$out/egress-test"; fi
        out="$dest"
        mkdir -p "$dest/app" "$dest/bridge"
        rsync -a --delete --exclude=build --exclude=.hvigor --exclude=.cxx --exclude=libs \
            --exclude=oh_modules --exclude=.idea --exclude=.sign "$app/" "$dest/app/"
        app="$dest/app"
        cp harmony/bridge/module.cpp "$dest/bridge/"
        if [[ "$mode" == profile ]]; then
            cp harmony/tests/profile/Index.ets "$app/entry/src/main/ets/pages/"
        fi
        if [[ "$mode" == recovery ]]; then
            cp harmony/tests/recovery/RecoveryLog.ets "$app/entry/src/main/ets/vpn/"
        fi
        if [[ "$mode" == device ]]; then
            cp harmony/tests/device/Index.ets "$app/entry/src/main/ets/pages/"
            cat harmony/tests/device/probe.d.ts >> "$app/entry/src/main/cpp/types/libxdialbridge/Index.d.ts"
            echo 'target_compile_definitions(xdialbridge PRIVATE XDIAL_DEVICE_TEST)' >> "$app/entry/src/main/cpp/CMakeLists.txt"
        fi
        if [[ -d harmony/app/.sign ]]; then ln -sfn "$PWD/harmony/app/.sign" "$app/.sign"; fi
        ;;
    *) echo 'expected app, profile, egress, recovery or device' >&2; exit 2 ;;
esac
bash harmony/scripts/build-core.sh "$mode"
mkdir -p "$app/entry/libs/arm64-v8a"
cp "$out/libxdialcore.so" "$out/libxdialcore.h" "$app/entry/libs/arm64-v8a/"
cd "$app"
ohpm install
hvigorw --mode module -p module=entry@default -p product=default -p buildMode=debug assembleHap --no-daemon
hap=entry/build/default/outputs/default/entry-default-unsigned.hap
[[ -f "$hap" ]] || hap=entry/build/default/outputs/default/entry-default-signed.hap
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
unzip -q "$hap" module.json 'libs/arm64-v8a/*.so' -d "$tmp"
python3 - "$tmp/module.json" "$hap" "$mode" <<'PYTHON'
import json, sys, zipfile
with zipfile.ZipFile(sys.argv[2]) as package:
    modules = package.read('ets/modules.abc')
    if (b'PROFILE_OK' in modules) != (sys.argv[3] == 'profile'):
        sys.exit('unexpected profile test configuration')
    observer = b'recovery07.log' in modules
    if observer != (sys.argv[3] == 'recovery'):
        sys.exit('unexpected recovery observer configuration')
with open(sys.argv[1]) as f:
    if json.load(f)['app']['bundleName'] != 'com.xd.xdial.debug':
        sys.exit('unexpected debug bundle name')
PYTHON
libs="$tmp/libs/arm64-v8a"
"$OHOS_SDK/native/llvm/bin/llvm-readelf" -d "$libs/libxdialbridge.so" > "$tmp/deps"
grep -Fq '[libxdialcore.so]' "$tmp/deps"
symbols=$("$OHOS_SDK/native/llvm/bin/llvm-nm" -D --defined-only "$libs/libxdialcore.so")
for api in XDialCreate XDialRelease XDialNetwork XDialValidateProfile XDialPrepare XDialStart XDialTraffic XDialRecover XDialSelectScenario; do
    grep -q " T $api$" <<< "$symbols"
done
if [[ "$mode" == device ]]; then
    grep -q ' T XDialVerify$' <<< "$symbols"
elif grep -q ' T XDialVerify$' <<< "$symbols"; then
    echo 'unexpected verification entry in app' >&2
    exit 1
fi
trace=0
if LC_ALL=C grep -aq 'xdial06-dns.log' "$libs/libxdialcore.so"; then trace=1; fi
if [[ "$mode" == egress ]]; then
    [[ "$trace" == 1 ]]
else
    [[ "$trace" == 0 ]]
fi
