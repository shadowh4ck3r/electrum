#!/usr/bin/env bash
# Fetches BeeWare's Python-Apple-support and builds iOS site-packages for Electrum.
# Run on macOS from contrib/ios.  Output: build/support, build/app_packages, build/app
set -euo pipefail
cd "$(dirname "$0")/.."
REPO_ROOT="$(cd ../.. && pwd)"
PY_VER="${PY_VER:-3.13}"
# Verify the exact tag at https://github.com/beeware/Python-Apple-support/releases
SUPPORT_TAG="${SUPPORT_TAG:-3.13-b10}"
SUPPORT_URL="${SUPPORT_URL:-https://github.com/beeware/Python-Apple-support/releases/download/${SUPPORT_TAG}/Python-${PY_VER}-iOS-support.${SUPPORT_TAG#*-}.tar.gz}"
BEEWARE_INDEX="https://pypi.anaconda.org/beeware/simple"
PLATFORM="${PIP_PLATFORM:-ios_13_0_arm64_iphoneos}"

mkdir -p build/support build/app build/app_packages
if [ ! -d build/support/Python.xcframework ]; then
  curl -L --fail "$SUPPORT_URL" | tar -xz -C build/support
fi

# 1) Electrum itself (pure python) -> build/app
rm -rf build/app/electrum
cp -R "$REPO_ROOT/electrum" build/app/electrum
rm -rf build/app/electrum/gui/qt build/app/electrum/gui/qml build/app/electrum/gui/text.py build/app/electrum/gui/stdio.py
find build/app -name '__pycache__' -prune -exec rm -rf {} +

# 2) Third-party deps for the iOS device platform.
#    Phase A: packages that need iOS binary wheels (BeeWare index).
#    Phase B: pure-python packages that only ship as sdist: electrum_ecc, electrum_aionostr.
python3 -m pip install --upgrade pip
grep -viE '^(electrum_ecc|electrum_aionostr)' "$REPO_ROOT/contrib/requirements/requirements.txt" > build/req-ios.txt
python3 -m pip install --target build/app_packages \
  --platform "$PLATFORM" --implementation cp --python-version "${PY_VER}" --only-binary=:all: \
  --extra-index-url "$BEEWARE_INDEX" \
  -r build/req-ios.txt \
  "cryptography==47.0.0" certifi || {
    echo "!! A dependency has no iOS wheel. See contrib/ios/README.md, 'Native dependencies'." >&2
    exit 1
  }
python3 -m pip install --target build/app_packages --no-deps --upgrade \
  "electrum_ecc>=0.0.4,<0.1" "electrum_aionostr>=0.1.0,<0.2" || {
    echo "!! Could not install electrum_ecc / electrum_aionostr." >&2
    exit 1
  }

# 2b) Optional second crypto backend. Electrum needs pycryptodomex OR cryptography; cryptography
#     (Rust) is installed above. If BeeWare publishes an iOS wheel for pycryptodomex (plain C), take it
#     as a fallback; otherwise carry on with cryptography only.
python3 -m pip install --target build/app_packages --no-deps --upgrade \
  --platform "$PLATFORM" --implementation cp --python-version "${PY_VER}" --only-binary=:all: \
  --extra-index-url "$BEEWARE_INDEX" "pycryptodomex>=3.7" \
  || echo "note: no iOS wheel for pycryptodomex; using cryptography only"

# 3) electrum_ecc's sdist build compiles a libsecp256k1 for the *runner* (macOS x86_64) and
#    ships it inside the package. That binary can never load on an iPhone: remove it. The real
#    iOS library comes from build_libsecp256k1.sh and is embedded as a framework.
find build/app_packages/electrum_ecc -name 'libsecp256k1*' -print -delete
python3 scripts/patch_electrum_ecc.py build/app_packages
# cryptography is left untouched (its Rust extension checks the exact '47.0.0.dev1' string).
# electrum_aionostr and electrum.util.versiontuple are made tolerant of the '.devN' suffix instead.
python3 scripts/patch_electrum_aionostr.py build/app_packages
python3 scripts/smoke_crypto_versions.py build/app_packages build/app
# 3b) Record which cryptography binary is bundled; enforced against crypto-lock.txt when that file exists.
python3 scripts/crypto_fingerprint.py build/app_packages build/crypto-fingerprint.txt crypto-lock.txt

# 4) Fail now (minutes before Xcode) if any package binary is not iOS arm64, a requirement is
#    unmet, or the import tree of the headless core references something that is not installed.
python3 scripts/audit_bundle.py --packages build/app_packages --src build/app
echo "support + packages ready"
