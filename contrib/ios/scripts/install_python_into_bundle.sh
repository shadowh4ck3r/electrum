#!/usr/bin/env bash
# Xcode pre-build phase: put the Python stdlib, Electrum and its packages into the
# .app and turn every binary extension (.so) into a framework (iOS requirement).
# Uses the helper shipped in Python.xcframework if the support package has one,
# otherwise does the same work itself. Verbose so CI logs show the real failure.
set -exo pipefail
cd "$PROJECT_DIR"
XCF="build/support/Python.xcframework"
export EXPANDED_CODE_SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"   # ad-hoc when unsigned
export CODESIGNING_FOLDER_PATH="${CODESIGNING_FOLDER_PATH:-$TARGET_BUILD_DIR/$FULL_PRODUCT_NAME}"
APP="$CODESIGNING_FOLDER_PATH"
mkdir -p "$APP"

echo "=== support package layout ==="
find build/support -maxdepth 4 -not -name '*.a' | head -80 || true

# --- libsecp256k1: embed as a real, signed framework (loose dylibs in app_packages are not
#     loadable/signable on iOS). electrum_ecc is patched to load it from Frameworks/. ---
embed_libsecp256k1() {
  local src="build/native/libsecp256k1.dylib"
  test -f "$src" || { echo "error: $src missing - run scripts/build_libsecp256k1.sh first"; exit 1; }
  local fw="Frameworks/libsecp256k1.framework"
  rm -rf "$APP/$fw"; mkdir -p "$APP/$fw"
  cp "$src" "$APP/$fw/libsecp256k1"
  cat > "$APP/$fw/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>libsecp256k1</string>
<key>CFBundleIdentifier</key><string>${PRODUCT_BUNDLE_IDENTIFIER:-org.electrum.ios}.libsecp256k1</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>libsecp256k1</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>${IPHONEOS_DEPLOYMENT_TARGET:-16.0}</string>
<key>CFBundleSupportedPlatforms</key><array><string>${PLATFORM_DISPLAY_NAME:-iPhoneOS}</string></array>
</dict></plist>
PLIST
  install_name_tool -id "@rpath/libsecp256k1.framework/libsecp256k1" "$APP/$fw/libsecp256k1"
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$APP/$fw"
  # never ship loose dylibs (e.g. a wrong-platform libsecp256k1) inside app_packages
  find "$APP/app_packages" -name '*.dylib' -print -delete
  echo "libsecp256k1 embedded as $fw"
}

UTILS="$(find build/support -name utils.sh | head -1 || true)"
if [ -n "$UTILS" ]; then
  echo "Using helper: $UTILS"
  source "$UTILS"
  install_python "$XCF" build/app build/app_packages
  embed_libsecp256k1
  exit 0
fi

echo "No utils.sh in support package; using built-in installer"

# --- pick the xcframework slice for the current SDK ---
SLICE=""
for d in "$XCF"/ios-*; do
  case "$(basename "$d")" in
    *simulator*) [ "${PLATFORM_NAME:-iphoneos}" = "iphonesimulator" ] && SLICE="$d" ;;
    *)           [ "${PLATFORM_NAME:-iphoneos}" != "iphonesimulator" ] && SLICE="$d" ;;
  esac
done
test -n "$SLICE" || { echo "error: no matching slice in $XCF"; ls -la "$XCF"; exit 1; }
test -d "$SLICE/lib" || { echo "error: $SLICE/lib missing"; ls -la "$SLICE"; exit 1; }

# --- copy stdlib, app code, packages ---
mkdir -p "$APP/python/lib" "$APP/app" "$APP/app_packages" "$APP/Frameworks"
rsync -au --delete "$SLICE/lib/" "$APP/python/lib/"
rsync -au --delete build/app/ "$APP/app/"
rsync -au --delete build/app_packages/ "$APP/app_packages/"

# --- convert each .so into Frameworks/<dotted.module>.framework + .fwork stub ---
install_dylib() {
  local base="$1" so="$2"
  local rel="${so#$APP/}"                       # path inside the bundle
  local sub="${rel#$base/}"                     # path inside the install base
  local mod; mod="$(echo "${sub%%.*}" | tr '/' '.')"
  local fw="Frameworks/$mod.framework"
  local bid; bid="$(echo "${PRODUCT_BUNDLE_IDENTIFIER:-org.electrum.ios}.$mod" | tr '_' '-')"
  mkdir -p "$APP/$fw"
  mv "$so" "$APP/$fw/$mod"
  echo "$fw/$mod" > "${so%.so}.fwork"           # stub the interpreter follows
  echo "${rel%.so}.fwork" > "$APP/$fw/$mod.origin" # back reference: the .fwork stub (what CPython expects)
  cat > "$APP/$fw/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$mod</string>
<key>CFBundleIdentifier</key><string>$bid</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>$mod</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>${IPHONEOS_DEPLOYMENT_TARGET:-16.0}</string>
<key>CFBundleSupportedPlatforms</key><array><string>${PLATFORM_DISPLAY_NAME:-iPhoneOS}</string></array>
</dict></plist>
PLIST
  install_name_tool -id "@rpath/$fw/$mod" "$APP/$fw/$mod"
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$APP/$fw"
}

convert_dir() {
  local base="$1"
  [ -d "$APP/$base" ] || return 0
  while IFS= read -r -d '' so; do install_dylib "$base" "$so"; done \
    < <(find "$APP/$base" -name '*.so' -print0)
}
PYDIR="$(cd "$APP/python/lib" && ls -d python3.* | head -1)"
convert_dir "python/lib/$PYDIR/lib-dynload"
convert_dir "app_packages"
convert_dir "app"
embed_libsecp256k1
echo "Python bundled into $APP"
