#!/usr/bin/env bash
# Xcode pre-build phase. Uses the helper shipped inside Python.xcframework
# (Python-Apple-support >= 3.13) to copy the stdlib and convert binary modules
# into frameworks. Verbose on purpose so CI logs show the real failure.
set -exo pipefail
cd "$PROJECT_DIR"
XCF="build/support/Python.xcframework"
UTILS="$XCF/build/utils.sh"
ls -la "$XCF" "$XCF/build" || true
test -f "$UTILS" || { echo "error: utils.sh missing at $PROJECT_DIR/$UTILS"; exit 1; }
# CI builds are unsigned: the helper runs `codesign --sign "$EXPANDED_CODE_SIGN_IDENTITY"`,
# which fails on an empty identity. Fall back to ad-hoc ("-"); AltStore/Sideloadly re-sign later.
export EXPANDED_CODE_SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
export CODESIGNING_FOLDER_PATH="${CODESIGNING_FOLDER_PATH:-$TARGET_BUILD_DIR/$FULL_PRODUCT_NAME}"
mkdir -p "$CODESIGNING_FOLDER_PATH"
# Paths are relative to $PROJECT_DIR (works whether the helper uses cwd or $PROJECT_DIR).
source "$UTILS"
install_python "$XCF" build/app build/app_packages
