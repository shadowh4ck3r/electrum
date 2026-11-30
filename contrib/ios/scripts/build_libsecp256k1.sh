#!/usr/bin/env bash
# Cross-compiles libsecp256k1 (same flags as contrib/make_libsecp256k1.sh) for iOS arm64.
# Output: contrib/ios/build/native/libsecp256k1.dylib  (NOT inside app_packages).
# install_python_into_bundle.sh wraps it into Electrum.app/Frameworks/libsecp256k1.framework
# and the patched electrum_ecc loads it from there.
set -euo pipefail
cd "$(dirname "$0")/.."
LIBSECP_VERSION="6e2c8bc4ecdc6e71dbe7a368f360d8d453ce435d"
mkdir -p build/secp build/native && cd build/secp
[ -d secp256k1 ] || git clone https://github.com/bitcoin-core/secp256k1.git
cd secp256k1
git checkout "$LIBSECP_VERSION"
make distclean >/dev/null 2>&1 || true
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
export CC="$(xcrun --sdk iphoneos -f clang) -arch arm64 -isysroot $SDK -miphoneos-version-min=13.0"
./autogen.sh
./configure --host=arm64-apple-darwin --enable-module-recovery --enable-module-extrakeys \
  --enable-module-schnorrsig --enable-experimental --enable-module-ecdh \
  --disable-benchmark --disable-tests --disable-static --enable-shared
make -j"$(sysctl -n hw.ncpu)"
OUT="../../native/libsecp256k1.dylib"
cp -L .libs/libsecp256k1.dylib "$OUT"

# Fail the build here (not on the phone) if this is not an iOS arm64 binary.
ARCHS="$(lipo -archs "$OUT")"
[ "$ARCHS" = "arm64" ] || { echo "error: libsecp256k1 archs = '$ARCHS', expected arm64" >&2; exit 1; }
vtool -show-build "$OUT" | grep -q "platform IOS$" \
  || { echo "error: libsecp256k1 is not built for platform IOS" >&2; vtool -show-build "$OUT" >&2; exit 1; }
for sym in secp256k1_ecdsa_sign_recoverable secp256k1_ecdsa_recover secp256k1_schnorrsig_sign32 secp256k1_ecdh; do
  nm -gU "$OUT" | grep -q "_$sym$" || { echo "error: $sym missing from libsecp256k1" >&2; exit 1; }
done
echo "libsecp256k1 (iOS arm64) ready: $OUT"
