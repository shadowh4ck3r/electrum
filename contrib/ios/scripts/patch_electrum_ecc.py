#!/usr/bin/env python3
"""Patch the pip-installed electrum_ecc so it can load libsecp256k1 on iOS.

CPython on iOS reports sys.platform == 'ios'. electrum_ecc only knows 'darwin', 'win32',
Android and "everything else = Linux (.so)", so it never finds the library on iOS.
We add the embedded framework as the first candidate path:
    Electrum.app/Frameworks/libsecp256k1.framework/libsecp256k1
and include the real dlopen errors in the ImportError so failures are diagnosable on-device.

usage: patch_electrum_ecc.py <site-packages dir>      (fails loudly if the source changed)
"""
import pathlib
import sys

MARK = "# --- iOS patch (contrib/ios/scripts/patch_electrum_ecc.py)"

EDITS = [
    (
        "    library_paths = []\n",
        "    library_paths = []\n"
        f"    if sys.platform == 'ios':  {MARK}\n"
        "        _app_root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))\n"
        "        library_paths.append(os.path.join(\n"
        "            _app_root, 'Frameworks', 'libsecp256k1.framework', 'libsecp256k1'))\n",
    ),
    (
        "        _logger.error(f'libsecp256k1 library failed to load. exceptions: {repr(exceptions)}')\n",
        "        globals()['_LOAD_EXCEPTIONS'] = repr(exceptions)\n"
        "        _logger.error(f'libsecp256k1 library failed to load. exceptions: {repr(exceptions)}')\n",
    ),
    (
        '    raise ImportError("Failed to load libsecp256k1")\n',
        '    raise ImportError("Failed to load libsecp256k1: " + globals().get(\'_LOAD_EXCEPTIONS\', \'(no details)\'))\n',
    ),
]


def main() -> int:
    target = pathlib.Path(sys.argv[1]) / "electrum_ecc" / "ecc_fast.py"
    src = target.read_text()
    if MARK in src:
        print(f"{target}: already patched")
        return 0
    for old, new in EDITS:
        if src.count(old) != 1:
            print(f"error: expected exactly one occurrence in {target} of:\n{old}", file=sys.stderr)
            print("electrum_ecc changed upstream; update contrib/ios/scripts/patch_electrum_ecc.py", file=sys.stderr)
            return 1
        src = src.replace(old, new)
    compile(src, str(target), "exec")  # syntax check
    target.write_text(src)
    print(f"{target}: patched for iOS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
