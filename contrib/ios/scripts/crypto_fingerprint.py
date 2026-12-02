#!/usr/bin/env python3
"""Records exactly which `cryptography` build is bundled, and optionally enforces a lock.

BeeWare's iOS wheel of `cryptography` is a development snapshot (it reports 47.0.0.dev1) and is the only
iOS build published. We cannot swap it for a stable release, so every build prints the SHA-256 of its native
(Rust) extension. If contrib/ios/crypto-lock.txt exists it must contain a line `rust_sha256=<hex>` and the
build FAILS when the bundled binary differs, so a silently replaced wheel can never reach a release.

usage: crypto_fingerprint.py <app_packages> <out_file> [<lock_file>]
"""
import glob
import hashlib
import os
import re
import sys


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def main(argv):
    pkgs, out = argv[1], argv[2]
    lock = argv[3] if len(argv) > 3 else None
    about = os.path.join(pkgs, 'cryptography', '__about__.py')
    version = 'unknown'
    if os.path.isfile(about):
        m = re.search(r'^__version__\s*=\s*["\']([^"\']+)["\']', open(about, errors='replace').read(), re.M)
        version = m.group(1) if m else version
    dist = sorted(os.path.basename(p) for p in glob.glob(os.path.join(pkgs, 'cryptography-*.dist-info')))
    rust = os.path.join(pkgs, 'cryptography', 'hazmat', 'bindings', '_rust.abi3.so')
    if not os.path.isfile(rust):
        print("::error::cryptography's native extension (_rust.abi3.so) was not found in the iOS packages")
        return 1
    digest = sha256(rust)
    lines = [f"cryptography_version={version}",
             f"cryptography_metadata={dist[0] if dist else 'unknown'}",
             f"rust_sha256={digest}"]
    with open(out, 'w') as f:
        f.write('\n'.join(lines) + '\n')
    print('\n'.join(lines))
    if 'dev' in version:
        print(f"::notice::cryptography {version} is a development snapshot (the only iOS build published); "
              "fingerprint recorded in the run summary.")
    if lock and os.path.isfile(lock):
        want = next((l.split('=', 1)[1].strip() for l in open(lock) if l.startswith('rust_sha256=')), None)
        if not want:
            print(f"::error::{lock} has no rust_sha256=<hex> line")
            return 1
        if want.lower() != digest:
            print(f"::error::bundled cryptography binary differs from {lock}: expected {want}, got {digest}. "
                  "If you updated it on purpose, review it and update the lock file.")
            return 1
        print("crypto-lock: bundled cryptography matches contrib/ios/crypto-lock.txt")
    else:
        print(f"::notice::No crypto-lock.txt yet. To enforce this exact build, commit contrib/ios/crypto-lock.txt "
              f"containing: rust_sha256={digest}")
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
