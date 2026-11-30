#!/usr/bin/env bash
# Xcode pre-build phase. Uses the helper shipped inside Python.xcframework
# (Python-Apple-support >= 3.13) to copy the stdlib and convert binary modules
# into signed frameworks. Verify the helper name against your support package.
set -euo pipefail
source "$PROJECT_DIR/build/support/Python.xcframework/build/utils.sh"
install_python "$PROJECT_DIR/build/support/Python.xcframework" app app_packages
