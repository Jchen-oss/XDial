#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
D="${DEVECO:-/Applications/DevEco-Studio.app/Contents}"
export JAVA_HOME="$D/jbr/Contents/Home" DEVECO_SDK_HOME="$D/sdk"
export PATH="$JAVA_HOME/bin:$D/tools/node/bin:$D/tools/ohpm/bin:$D/tools/hvigor/bin:$PATH"
bash harmony/spike/build-core.sh so
app=harmony/spike/app
mkdir -p "$app/entry/libs/arm64-v8a"
cp build/harmony/{libxdialcore,liblog}.so "$app/entry/libs/arm64-v8a/"
cd "$app"
ohpm install
hvigorw --mode module -p module=entry@default -p product=default -p buildMode=debug assembleHap --no-daemon
