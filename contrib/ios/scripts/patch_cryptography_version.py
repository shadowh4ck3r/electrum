#!/usr/bin/env python3
"""Normalize cryptography.__version__ so Electrum accepts the iOS wheel.

The BeeWare iOS wheel of cryptography ships `__version__ = "47.0.0.dev1"` in
cryptography/__about__.py (its metadata says 47.0.0). Electrum -- electrum/crypto.py AND
electrum_aionostr/crypto_aes.py -- checks the backend with
    versiontuple(cryptography.__version__)  ==  tuple(map(int, v.split(".")))
inside `try: ... except Exception: pass`. int("dev1") raises, the exception is swallowed, and
Electrum reports "at least one of ('pycryptodomex', 'cryptography') needs to be installed"
even though cryptography imports and works fine.

We strip any pre/dev/post suffix so the version is plain dotted integers.

usage: patch_cryptography_version.py <site-packages dir>
"""
import pathlib
import re
import sys


def main() -> int:
    about = pathlib.Path(sys.argv[1]) / "cryptography" / "__about__.py"
    src = about.read_text()
    m = re.search(r'^__version__ = "([^"]+)"[ \t]*(?:#.*)?$', src, re.M)
    if not m:
        print(f"error: no __version__ line found in {about}", file=sys.stderr)
        return 1
    ver = m.group(1)
    clean = re.match(r"\d+(?:\.\d+)*", ver)
    if not clean or clean.group(0).count(".") < 1:
        print(f"error: cannot normalize cryptography version {ver!r}", file=sys.stderr)
        return 1
    clean = clean.group(0)
    if clean == ver:
        print(f"cryptography version {ver} is already plain integers")
        return 0
    about.write_text(src.replace(m.group(0), f'__version__ = "{clean}"  # iOS build: was "{ver}"', 1))
    print(f"cryptography.__version__: {ver} -> {clean}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
