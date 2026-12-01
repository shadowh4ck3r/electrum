#!/usr/bin/env python3
"""Make the pip-installed electrum_aionostr tolerate pre/dev version suffixes.

The BeeWare iOS wheel of `cryptography` reports __version__ == "47.0.0.dev1" (and its Rust
extension checks that exact string, so cryptography itself must stay untouched). electrum_aionostr
(crypto_aes.py) accepts a crypto backend only if `tuple(map(int, __version__.split(".")))`
succeeds, inside `try: ... except Exception: pass`; "dev1" is not an int, the error is swallowed and
it raises "at least one of ('pycryptodomex', 'cryptography') needs to be installed".

This script rewrites, using the AST (so exact formatting does not matter):
  * every call  versiontuple(...)                  -> _ios_versiontuple(...)
  * every inline tuple(map(int, <x>.split(".")))   -> _ios_versiontuple(<x>)   (version-related ones)
and inserts the tolerant `_ios_versiontuple` helper ahead of the first real statement.
It fails loudly if it finds nothing to patch (upstream changed -> update this script).

usage: patch_electrum_aionostr.py <site-packages dir>
"""
import ast
import pathlib
import sys

MARK = "# --- iOS patch (contrib/ios/scripts/patch_electrum_aionostr.py)"
HELPER = f'''{MARK}
def _ios_versiontuple(v):
    """'47.0.0.dev1' -> (47, 0, 0); '2.1rc1' -> (2, 1). Raises ValueError if no leading integer."""
    import re as _re
    parts = []
    for p in str(v).split("."):
        m = _re.match(r"\\d+", p)
        if m is None:
            break
        parts.append(int(m.group(0)))
        if m.end() != len(p):
            break
    if not parts:
        raise ValueError(f"invalid version string: {{v!r}}")
    return tuple(parts)
# --- end iOS patch

'''


def _is_tuple_map_int(node):
    """tuple(map(int, <expr>.split(...))) -> the <expr> node, else None"""
    if not (isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "tuple"
            and len(node.args) == 1 and isinstance(node.args[0], ast.Call)):
        return None
    m = node.args[0]
    if not (isinstance(m.func, ast.Name) and m.func.id == "map" and len(m.args) == 2
            and isinstance(m.args[0], ast.Name) and m.args[0].id == "int"):
        return None
    sp = m.args[1]
    if isinstance(sp, ast.Call) and isinstance(sp.func, ast.Attribute) and sp.func.attr == "split":
        return sp.func.value
    return None


def patch_source(src: str):
    """-> (new_src, number_of_rewrites)"""
    tree = ast.parse(src)
    lines = src.splitlines(keepends=True)
    edits = []  # (lineno, col, end_lineno, end_col, replacement)

    def seg(n):
        return ast.get_source_segment(src, n) or ""

    def visit(node, in_vt_func):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            in_vt_func = in_vt_func or node.name.lstrip("_") == "versiontuple"
        if isinstance(node, ast.Call):
            if isinstance(node.func, ast.Name) and node.func.id == "versiontuple":
                f = node.func
                edits.append((f.lineno, f.col_offset, f.end_lineno, f.end_col_offset, "_ios_versiontuple"))
            else:
                inner = _is_tuple_map_int(node)
                if inner is not None and (in_vt_func or "version" in seg(node).lower()):
                    edits.append((node.lineno, node.col_offset, node.end_lineno, node.end_col_offset,
                                  f"_ios_versiontuple({seg(inner)})"))
                    return  # do not descend into the replaced expression
        for child in ast.iter_child_nodes(node):
            visit(child, in_vt_func)

    visit(tree, False)
    if not edits:
        return src, 0
    # lines are measured in utf-8 bytes by ast: apply on bytes per line, last edit first
    blines = [l.encode() for l in lines]
    for (l1, c1, l2, c2, rep) in sorted(edits, reverse=True):
        head = blines[l1 - 1][:c1]
        tail = blines[l2 - 1][c2:]
        blines[l1 - 1:l2] = [head + rep.encode() + tail]
    out = b"".join(blines).decode()
    # insert helper before the first statement that is not the docstring / __future__ import
    insert_at = 0
    for n in tree.body:
        is_doc = isinstance(n, ast.Expr) and isinstance(getattr(n, "value", None), ast.Constant) \
            and isinstance(n.value.value, str)
        is_future = isinstance(n, ast.ImportFrom) and n.module == "__future__"
        if is_doc or is_future:
            insert_at = n.end_lineno
            continue
        break
    olines = out.splitlines(keepends=True)
    olines.insert(insert_at, HELPER)
    return "".join(olines), len(edits)


def main() -> int:
    pkg = pathlib.Path(sys.argv[1]) / "electrum_aionostr"
    if not pkg.is_dir():
        print(f"error: {pkg} not found", file=sys.stderr)
        return 1
    total = 0
    for f in sorted(pkg.rglob("*.py")):
        src = f.read_text()
        if MARK in src:
            print(f"{f.name}: already patched")
            total += 1
            continue
        if "version" not in src.lower():
            continue
        new, n = patch_source(src)
        if not n:
            continue
        compile(new, str(f), "exec")  # syntax check before writing
        f.write_text(new)
        print(f"{f.relative_to(pkg.parent)}: {n} version parse(s) made tolerant")
        total += n
    if not total:
        print("error: found no version parsing in electrum_aionostr to patch; the package changed upstream "
              "-> update contrib/ios/scripts/patch_electrum_aionostr.py", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
