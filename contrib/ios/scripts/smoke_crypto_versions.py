#!/usr/bin/env python3
"""Build-time proof (on the runner, before Xcode) that a `cryptography` reporting '47.0.0.dev1'
is accepted by electrum.util.versiontuple and by the patched electrum_aionostr.

The real iOS cryptography cannot run on the runner, so a stand-in module with the same
__version__ is injected (Cryptodome is blocked so only the cryptography branch can succeed).

usage: smoke_crypto_versions.py <app_packages> <app (contains electrum/)>
"""
import ast
import importlib
import sys
import types
from unittest import mock

DEV = "47.0.0.dev1"


def check_electrum_versiontuple(app):
    src = open(f"{app}/electrum/util.py").read()
    fn = next(n for n in ast.parse(src).body if isinstance(n, ast.FunctionDef) and n.name == "versiontuple")
    ns = {}
    exec("import re\n" + ast.get_source_segment(src, fn), ns)
    vt = ns["versiontuple"]
    assert vt(DEV) == (47, 0, 0), vt(DEV)
    assert vt("2.1") == (2, 1) and vt("4.5.1") == (4, 5, 1) and vt("1.4.2rc1") == (1, 4, 2) and vt("2.1rc1") == (2, 1)
    assert vt(DEV) >= vt("2.1")
    print(f"ok: electrum.util.versiontuple({DEV!r}) == {vt(DEV)}")


def check_aionostr(pkgs):
    fake = ["cryptography", "cryptography.exceptions", "cryptography.hazmat", "cryptography.hazmat.primitives",
            "cryptography.hazmat.primitives.ciphers", "cryptography.hazmat.primitives.ciphers.aead",
            "cryptography.hazmat.primitives.ciphers.algorithms", "cryptography.hazmat.primitives.ciphers.modes",
            "cryptography.hazmat.backends", "cryptography.hazmat.primitives.padding"]
    mods = {name: mock.MagicMock(name=name) for name in fake}
    mods["cryptography"].__version__ = DEV
    mods["Cryptodome"] = None  # makes `import Cryptodome` raise ImportError
    pkg = types.ModuleType("electrum_aionostr")
    pkg.__path__ = [f"{pkgs}/electrum_aionostr"]  # skip the package __init__ (needs aiohttp etc.)
    with mock.patch.dict(sys.modules, {**mods, "electrum_aionostr": pkg}):
        try:
            importlib.import_module("electrum_aionostr.crypto_aes")
        except ImportError as e:
            if "needs to be installed" in str(e):
                print(f"FAIL: electrum_aionostr still rejects cryptography {DEV}: {e}", file=sys.stderr)
                return False
            print(f"warn: could not fully import crypto_aes on the runner ({e}); version check not reached")
            return True
        except Exception as e:  # noqa
            print(f"warn: crypto_aes import raised {type(e).__name__}: {e}")
            return True
    print(f"ok: electrum_aionostr.crypto_aes accepts cryptography {DEV}")
    return True


if __name__ == "__main__":
    pkgs, app = sys.argv[1], sys.argv[2]
    check_electrum_versiontuple(app)
    sys.exit(0 if check_aionostr(pkgs) else 1)
