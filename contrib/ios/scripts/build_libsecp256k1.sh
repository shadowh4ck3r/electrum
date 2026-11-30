#!/usr/bin/env bash
# Cross-compiles libsecp256k1 (same flags as contrib/make_libsecp256k1.sh) for
# iOS arm64 and drops it into build/app_packages/electrum_ecc/ as libsecp256k1.dylib.
# The dylib must be wrapped in a .framework by install_python_into_bundle.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
LIBSECP_VERSION="6e2c8bc4ecdc6e71dbe7a368f360d8d453ce435d"
mkdir -p build/secp && cd build/secp
[ -d secp256k1 ] || git clone https://github.com/bitcoin-core/secp256k1.git
cd secp256k1
git checkout "$LIBSECP_VERSION"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
export CC="$(xcrun --sdk iphoneos -f clang) -arch arm64 -isysroot $SDK -miphoneos-version-min=13.0"
./autogen.sh
./configure --host=arm64-apple-darwin --enable-module-recovery --enable-module-extrakeys \
  --enable-module-schnorrsig --enable-experimental --enable-module-ecdh \
  --disable-benchmark --disable-tests --disable-static --enable-shared
make -j"$(sysctl -n hw.ncpu)"
mkdir -p ../../app_packages/electrum_ecc
cp .libs/libsecp256k1.*.dylib ../../app_packages/electrum_ecc/libsecp256k1.dylib 2>/dev/null \
  || cp .libs/libsecp256k1.dylib ../../app_packages/electrum_ecc/libsecp256k1.dylib
