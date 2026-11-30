#!/usr/bin/env bash
# CI gate: fail the build if the .app would crash on launch because of native libraries.
set -euo pipefail
APP="$1"
FW="$APP/Frameworks/libsecp256k1.framework/libsecp256k1"
test -f "$FW" || { echo "::error::missing $FW"; exit 1; }
test -f "$APP/Frameworks/Python.framework/Python" || { echo "::error::Python.framework not embedded"; exit 1; }
LOOSE="$(find "$APP/app_packages" "$APP/app" -name '*.dylib' || true)"
[ -z "$LOOSE" ] || { echo "::error::loose dylibs in bundle: $LOOSE"; exit 1; }
for f in "$FW" "$APP/Frameworks/Python.framework/Python"; do
  [ "$(lipo -archs "$f")" = "arm64" ] || { echo "::error::$f is not arm64"; exit 1; }
  vtool -show-build "$f" | grep -q "platform IOS$" || { echo "::error::$f is not an iOS binary"; exit 1; }
done
grep -q "iOS patch" "$APP/app_packages/electrum_ecc/ecc_fast.py" || { echo "::error::electrum_ecc not patched"; exit 1; }
echo "bundle OK"
