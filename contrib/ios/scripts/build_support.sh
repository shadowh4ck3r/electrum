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

# 2) Third-party deps for the iOS device platform. Binary wheels come from
#    BeeWare's index (cryptography, aiohttp, multidict, yarl, frozenlist, ...).
python3 -m pip install --upgrade pip
python3 -m pip install --target build/app_packages \
  --platform "$PLATFORM" --implementation cp --python-version "${PY_VER}" --only-binary=:all: \
  --extra-index-url "$BEEWARE_INDEX" \
  -r "$REPO_ROOT/contrib/requirements/requirements.txt" \
  "cryptography>=2.6" certifi || {
    echo "!! A dependency has no iOS wheel. See contrib/ios/README.md, 'Native dependencies'." >&2
    exit 1
  }
echo "support + packages ready"
