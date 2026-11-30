#!/usr/bin/env bash
# CI gate: static audit of the built .app (arch/platform of every Mach-O, dependency resolution,
# fwork/framework layout, requirement + import-tree check, crypto backend, electrum_ecc patch).
set -euo pipefail
exec python3 "$(dirname "$0")/audit_bundle.py" --app "$1"
