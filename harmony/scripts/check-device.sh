#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
sdk="${OHOS_SDK:-/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony}"
hdc=("$sdk/toolchains/hdc" -t "${1:?pass an explicit hdc target}")
out=build/harmony
bash harmony/scripts/build-core.sh
"$sdk/native/llvm/bin/aarch64-unknown-linux-ohos-clang" harmony/tests/loader/main.c -ldl -o "$out/loader"
remote="/data/local/tmp/xdial-check-$$-$RANDOM"
"${hdc[@]}" shell "mkdir $remote && echo created" | grep -q created
trap '"${hdc[@]}" shell "rm -f $remote/loader $remote/libcheck.so; rmdir $remote"' EXIT
for file in loader libcheck.so; do
    "${hdc[@]}" file send "$out/$file" "$remote/$file"
done
"${hdc[@]}" shell "cd $remote && chmod 700 loader && ./loader && echo XDIAL_CHECK_OK" | tee "$out/device.log"
grep -q '^XDIAL_CHECK_OK' "$out/device.log"
