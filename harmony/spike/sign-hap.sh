#!/usr/bin/env bash
# Self-sign the spike HAP with the OpenHarmony test keys shipped in the SDK.
#   bash harmony/spike/sign-hap.sh [device-udid ...]
# No Huawei account involved. Outputs build/harmony/sign/entry-signed.hap.
# Only for local verification; HarmonyOS retail devices may reject this chain.
set -euo pipefail
cd "$(dirname "$0")/../.."
D="${DEVECO:-/Applications/DevEco-Studio.app/Contents}"
L="$D/sdk/default/openharmony/toolchains/lib"; J="$D/jbr/Contents/Home/bin"
HDC="$D/sdk/default/openharmony/toolchains/hdc"
OUT="$PWD/build/harmony/sign"; mkdir -p "$OUT"
HAP="harmony/spike/app/entry/build/default/outputs/default/entry-default-unsigned.hap"
P12="$L/OpenHarmony.p12"; PW=123456
udids=("$@")
if [ ${#udids[@]} -eq 0 ]; then
  udids=("$("$HDC" shell "bm get --udid" | tail -1 | tr -d '\r[:space:]')")
fi
# The SDK keystore holds the OpenHarmony keys but only a self-signed placeholder
# for the app leaf. Issue a fresh leaf with the "application ca" key and chain it
# to the official root + sub CA certificates carried in OpenHarmonyProfileDebug.pem.
cp "$P12" "$OUT/OpenHarmony.p12"; P12="$OUT/OpenHarmony.p12"
python3 - "$L/OpenHarmonyProfileDebug.pem" "$OUT" <<'PY'
import re, sys
certs = re.findall(r'-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----', open(sys.argv[1]).read(), re.S)
open(f"{sys.argv[2]}/root-ca.cer", "w").write(certs[0] + "\n")
open(f"{sys.argv[2]}/sub-ca.cer", "w").write(certs[1] + "\n")
PY
"$J/java" -jar "$L/hap-sign-tool.jar" generate-app-cert -keyAlias "openharmony application release" -keyPwd "$PW" \
  -issuer "C=CN,O=OpenHarmony,OU=OpenHarmony Team,CN=OpenHarmony Application CA" \
  -issuerKeyAlias "openharmony application ca" -issuerKeyPwd "$PW" \
  -subject "C=CN,O=OpenHarmony,OU=OpenHarmony Team,CN=OpenHarmony Application Release" \
  -validity 365 -signAlg SHA256withECDSA -keystoreFile "$P12" -keystorePwd "$PW" \
  -outForm certChain -rootCaCertFile "$OUT/root-ca.cer" -subCaCertFile "$OUT/sub-ca.cer" -outFile "$OUT/app-chain.pem"
python3 - "$OUT/app-chain.pem" "$OUT/app-leaf.pem" <<'PY'
import re, sys
certs = re.findall(r'-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----', open(sys.argv[1]).read(), re.S)
open(sys.argv[2], "w").write(certs[0] + "\n")
PY
python3 - "$L/UnsgnedDebugProfileTemplate.json" "$OUT/app-leaf.pem" "$OUT/profile.json" "${udids[@]}" <<'PY'
import json, sys, time, uuid
tpl, leaf, out, *udids = sys.argv[1:]
p = json.load(open(tpl))
now = int(time.time())
p["uuid"] = str(uuid.uuid4())
p["validity"] = {"not-before": now - 86400, "not-after": now + 365 * 86400}
p["bundle-info"]["bundle-name"] = "com.xd.xdial.harmonyspike"
p["bundle-info"]["development-certificate"] = open(leaf).read()
p["debug-info"]["device-ids"] = udids
json.dump(p, open(out, "w"), indent=2)
PY
"$J/java" -jar "$L/hap-sign-tool.jar" sign-profile -mode localSign \
  -keyAlias "openharmony application profile debug" -keyPwd "$PW" \
  -profileCertFile "$L/OpenHarmonyProfileDebug.pem" -inFile "$OUT/profile.json" \
  -signAlg SHA256withECDSA -keystoreFile "$P12" -keystorePwd "$PW" -outFile "$OUT/profile.p7b"
"$J/java" -jar "$L/hap-sign-tool.jar" sign-app -mode localSign \
  -keyAlias "openharmony application release" -keyPwd "$PW" \
  -appCertFile "$OUT/app-chain.pem" -profileFile "$OUT/profile.p7b" -inFile "$HAP" \
  -signAlg SHA256withECDSA -keystoreFile "$P12" -keystorePwd "$PW" -outFile "$OUT/entry-signed.hap" -signCode 1
ls -la "$OUT/entry-signed.hap"
