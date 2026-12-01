#!/usr/bin/env python3
"""Static audit of the iOS build. Pure stdlib + pip's vendored `packaging`; runs on any OS.

  audit_bundle.py --app  <Electrum.app>          full audit of the built bundle (CI gate)
  audit_bundle.py --packages <app_packages> --src <build/app>
                                                 early check of pip output, before Xcode runs

Checks (every ERROR fails the build):
  1. Mach-O: every binary is arm64 + platform iOS (no macOS / simulator / x86_64 slices).
  2. Mach-O: every non-system dependency resolves inside the bundle (@rpath/..., etc.).
  3. Layout: no loose .so/.dylib outside Frameworks/; .fwork stubs, framework Info.plists and
     .origin back-references are consistent (what CPython's iOS importer expects).
  4. Dependencies: every Requires-Dist of every installed distribution is installed.
  5. Import tree: starting at the headless entry points, follow module-level imports through
     electrum/ and verify each third-party module is present in app_packages.
  6. A crypto backend (pycryptodomex and/or cryptography) is present and, for cryptography,
     its Rust extension is packaged.
Binaries cannot be *executed* off-device; the on-device preflight (ios_bridge/preflight.py)
does the runtime import test and shows any failure on screen.
"""
import argparse
import ast
import os
import plistlib
import re
import struct
import sys

CPU_ARM64 = 0x0100000C
PLAT_NAMES = {1: 'macOS', 2: 'iOS', 3: 'tvOS', 4: 'watchOS', 5: 'bridgeOS', 6: 'MacCatalyst',
              7: 'iOS-Simulator', 8: 'tvOS-Simulator', 9: 'watchOS-Simulator'}
LC_LOAD_DYLIBS = {0xC, 0x80000018, 0x8000001F, 0x80000023}  # load, weak, reexport, upward
LC_ID_DYLIB, LC_RPATH, LC_BUILD_VERSION, LC_CODE_SIGNATURE = 0xD, 0x8000001C, 0x32, 0x1D
LC_VERSION_MIN = {0x24: 'macOS', 0x25: 'iOS', 0x2F: 'tvOS', 0x30: 'watchOS'}

errors, warnings = [], []


def err(msg):
    errors.append(msg)


def warn(msg):
    warnings.append(msg)


# ----------------------------------------------------------------------------- Mach-O
def _read_slice(fh, base):
    fh.seek(base)
    hdr = fh.read(32)
    if len(hdr) < 32 or struct.unpack('<I', hdr[:4])[0] != 0xFEEDFACF:
        return None
    cpu, _sub, ftype, ncmds, sizeofcmds, _fl = struct.unpack_from('<iiIIII', hdr, 4)
    cmds = fh.read(sizeofcmds)
    s = dict(cpu=cpu & 0xFFFFFFFF, ftype=ftype, platform=None, deps=[], rpaths=[], id=None, signed=False)
    pos = 0
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', cmds, pos)
        if cmd == LC_BUILD_VERSION:
            s['platform'] = PLAT_NAMES.get(struct.unpack_from('<I', cmds, pos + 8)[0], '?')
        elif cmd in LC_VERSION_MIN and s['platform'] is None:
            s['platform'] = LC_VERSION_MIN[cmd]
        elif cmd in LC_LOAD_DYLIBS or cmd in (LC_ID_DYLIB, LC_RPATH):
            off = struct.unpack_from('<I', cmds, pos + 8)[0]
            name = cmds[pos + off:pos + size].split(b'\0')[0].decode(errors='replace')
            if cmd == LC_ID_DYLIB:
                s['id'] = name
            elif cmd == LC_RPATH:
                s['rpaths'].append(name)
            else:
                s['deps'].append(name)
        elif cmd == LC_CODE_SIGNATURE:
            s['signed'] = True
        pos += size
    return s


def macho_slices(path):
    """-> list of slice dicts, or None when `path` is not a Mach-O file."""
    try:
        with open(path, 'rb') as fh:
            magic = fh.read(4)
            if magic == b'\xcf\xfa\xed\xfe':
                s = _read_slice(fh, 0)
                return [s] if s else None
            if magic == b'\xca\xfe\xba\xbe':
                n = struct.unpack('>I', fh.read(4))[0]
                if not 0 < n <= 8:  # java .class files share this magic
                    return None
                out = []
                for i in range(n):
                    fh.seek(8 + 20 * i)
                    _cpu, _sub, off, _size, _al = struct.unpack('>iiIII', fh.read(20))
                    s = _read_slice(fh, off)
                    if s is None:
                        return None
                    out.append(s)
                return out
    except OSError:
        pass
    return None


def walk_files(root):
    for dp, _dn, fn in os.walk(root):
        for f in fn:
            p = os.path.join(dp, f)
            if os.path.isfile(p) and not os.path.islink(p):
                yield p


def check_macho_platform(path, label, slices):
    for s in slices:
        if s['cpu'] != CPU_ARM64:
            err(f"{label}: slice cpu=0x{s['cpu']:x}, expected arm64 (0x100000c)")
        if s['platform'] != 'iOS':
            err(f"{label}: built for platform {s['platform']}, expected iOS")


def resolve_dep(app, binary, slice_, dep):
    if dep.startswith(('/usr/lib/', '/System/Library/')):
        return True
    if dep.startswith('@rpath/'):
        rest = dep[len('@rpath/'):]
        cands = [os.path.join(app, 'Frameworks', rest), os.path.join(app, rest)]
        for rp in slice_['rpaths']:
            rp = rp.replace('@executable_path', app).replace('@loader_path', os.path.dirname(binary))
            cands.append(os.path.join(rp, rest))
        return any(os.path.exists(c) for c in cands)
    if dep.startswith('@executable_path/'):
        return os.path.exists(os.path.join(app, dep[len('@executable_path/'):]))
    if dep.startswith('@loader_path/'):
        return os.path.exists(os.path.join(os.path.dirname(binary), dep[len('@loader_path/'):]))
    return False


# ----------------------------------------------------------------------------- bundle layout
def audit_bundle_macho_and_layout(app):
    counts = {'macho': 0, 'unsigned': 0}
    for p in walk_files(app):
        rel = os.path.relpath(p, app)
        sl = macho_slices(p)
        if sl is not None:
            counts['macho'] += 1
            check_macho_platform(p, rel, sl)
            for s in sl:
                if not s['signed'] and rel.startswith('Frameworks/'):
                    counts['unsigned'] += 1
                for dep in s['deps']:
                    if not resolve_dep(app, p, s, dep):
                        err(f"{rel}: dependency '{dep}' is not available in the bundle")
            if not rel.startswith('Frameworks/') and rel != os.path.basename(app).replace('.app', '') \
                    and not rel.endswith('.dylib') and not rel.endswith('.so'):
                if os.path.dirname(rel):  # unexpected Mach-O outside Frameworks
                    warn(f"{rel}: Mach-O outside Frameworks/")
        if (rel.endswith('.so') or rel.endswith('.dylib')) and not rel.startswith('Frameworks/'):
            err(f"{rel}: loose native library outside Frameworks/ (iOS only allows signed frameworks)")
    if counts['unsigned']:
        warn(f"{counts['unsigned']} framework binaries have no signature yet (fine for an unsigned IPA "
             "that Sideloadly/AltStore/Impactor re-signs)")
    print(f"  mach-o files checked: {counts['macho']}")

    # main executable must be able to find Frameworks/
    plist_path = os.path.join(app, 'Info.plist')
    if os.path.exists(plist_path):
        with open(plist_path, 'rb') as fh:
            exe = plistlib.load(fh).get('CFBundleExecutable')
        main = os.path.join(app, exe) if exe else None
        sl = macho_slices(main) if main and os.path.exists(main) else None
        if not sl:
            err("main executable not found / not Mach-O")
        elif not any('@executable_path/Frameworks' in r for s in sl for r in s['rpaths']):
            err("main executable has no LC_RPATH @executable_path/Frameworks")
    for must in ('Python.framework/Python', 'libsecp256k1.framework/libsecp256k1'):
        if not os.path.isfile(os.path.join(app, 'Frameworks', must)):
            err(f"Frameworks/{must} is missing")

    # .fwork stubs <-> frameworks
    n_fwork = 0
    for p in walk_files(app):
        if not p.endswith('.fwork'):
            continue
        n_fwork += 1
        rel = os.path.relpath(p, app)
        target = open(p).read().strip()
        tp = os.path.join(app, target)
        if not os.path.isfile(tp):
            err(f"{rel}: points to '{target}' which does not exist")
            continue
        fw_dir = os.path.dirname(tp)
        info = os.path.join(fw_dir, 'Info.plist')
        if not os.path.isfile(info):
            err(f"{os.path.relpath(fw_dir, app)}: framework has no Info.plist")
        else:
            with open(info, 'rb') as fh:
                pl = plistlib.load(fh)
            if pl.get('CFBundleExecutable') != os.path.basename(tp):
                err(f"{os.path.relpath(fw_dir, app)}: CFBundleExecutable != '{os.path.basename(tp)}'")
            if not re.fullmatch(r'[A-Za-z0-9.\-]+', pl.get('CFBundleIdentifier', '')):
                err(f"{os.path.relpath(fw_dir, app)}: invalid CFBundleIdentifier {pl.get('CFBundleIdentifier')!r}")
        origin = tp + '.origin'
        if not os.path.isfile(origin):
            warn(f"{target}: no .origin back-reference")
        else:
            o = open(origin).read().strip()
            if not o.endswith('.fwork') or not os.path.isfile(os.path.join(app, o)):
                err(f"{target}.origin = '{o}': must name the existing .fwork stub (CPython uses it for __file__)")
    print(f"  .fwork stubs checked: {n_fwork}")
    # every framework binary under Frameworks (except the 2 native libs) must be reachable by a stub
    stubbed = {open(p).read().strip() for p in walk_files(app) if p.endswith('.fwork')}
    for p in walk_files(os.path.join(app, 'Frameworks')):
        rel = os.path.relpath(p, app)
        if macho_slices(p) and rel not in stubbed and not rel.startswith(
                ('Frameworks/Python.framework', 'Frameworks/libsecp256k1.framework')):
            warn(f"{rel}: framework binary without a .fwork stub (nothing will import it)")


# ----------------------------------------------------------------------------- packages mode
def audit_packages_macho(pkgs):
    n = 0
    for p in walk_files(pkgs):
        sl = macho_slices(p)
        if sl is None:
            continue
        n += 1
        rel = os.path.relpath(p, pkgs)
        check_macho_platform(p, 'app_packages/' + rel, sl)
        if p.endswith('.dylib'):
            err(f"app_packages/{rel}: loose .dylib (must be a framework; build/native holds the real libsecp256k1)")
    print(f"  mach-o files in packages: {n}")


# ----------------------------------------------------------------------------- dependencies
def installed_dists(pkgs):
    out = {}
    for d in os.listdir(pkgs):
        if d.endswith('.dist-info') and os.path.isfile(os.path.join(pkgs, d, 'METADATA')):
            md = open(os.path.join(pkgs, d, 'METADATA'), errors='replace').read()
            m = re.search(r'^Name: (.+)$', md, re.M)
            if m:
                out[re.sub(r'[-_.]+', '-', m.group(1).strip()).lower()] = (d, md)
    return out


def audit_requirements(pkgs):
    try:
        from pip._vendor.packaging.requirements import Requirement
    except Exception:
        warn("pip's vendored 'packaging' unavailable: skipping Requires-Dist check")
        return
    env = {'sys_platform': 'ios', 'platform_system': 'iOS', 'os_name': 'posix', 'python_version': '3.13',
           'python_full_version': '3.13.5', 'implementation_name': 'cpython',
           'platform_python_implementation': 'CPython', 'platform_machine': 'arm64',
           'platform_release': '', 'platform_version': '', 'implementation_version': '3.13.5', 'extra': ''}
    dists = installed_dists(pkgs)
    print(f"  distributions installed: {len(dists)}")
    for name, (d, md) in sorted(dists.items()):
        for line in re.findall(r'^Requires-Dist: (.+)$', md, re.M):
            try:
                req = Requirement(line.strip())
            except Exception:
                continue
            try:
                if req.marker is not None and not req.marker.evaluate(env):
                    continue
            except Exception:
                pass  # unknown marker: assume it applies
            rn = re.sub(r'[-_.]+', '-', req.name).lower()
            if rn not in dists:
                err(f"{d}: requires '{req.name}' but it is not installed")


def top_level_names(pkgs):
    names = set()
    for n in os.listdir(pkgs):
        if n in ('__pycache__', 'bin') or n.endswith('.dist-info'):
            continue
        names.add(n.split('.')[0])
    return names


# ----------------------------------------------------------------------------- import tree
STD = set(sys.stdlib_module_names)


def _is_import_error_handler(h):
    if h.type is None:
        return True
    names = []
    for t in (h.type.elts if isinstance(h.type, ast.Tuple) else [h.type]):
        names.append(getattr(t, 'id', getattr(t, 'attr', '')))
    return any(n in ('ImportError', 'ModuleNotFoundError', 'Exception', 'BaseException') for n in names)


def module_level_imports(tree, pkg, is_pkg):
    """Imports executed at import time. -> list of (target_module, kind) with kind in
    'hard' | 'optional' (try/except ImportError) | 'conditional' (inside if/with/for...)."""
    out = []

    def add(mod, kind):
        out.append((mod, kind))

    def visit(nodes, kind):
        for n in nodes:
            if isinstance(n, ast.Import):
                for a in n.names:
                    add(a.name, kind)
            elif isinstance(n, ast.ImportFrom):
                if n.level:
                    parts = pkg.split('.')
                    up = n.level - 1
                    base = parts[:len(parts) - up] if up else parts
                    mod = '.'.join(base + ([n.module] if n.module else []))
                else:
                    mod = n.module
                if mod:
                    add(mod, kind)
                    for a in n.names:  # `from pkg import submodule`
                        add(mod + '.' + a.name, 'sub:' + kind)
            elif isinstance(n, ast.Try):
                opt = any(_is_import_error_handler(h) for h in n.handlers)
                visit(n.body, 'optional' if opt else 'conditional')
                for h in n.handlers:
                    visit(h.body, 'conditional')
                visit(n.orelse, 'conditional')
                visit(n.finalbody, 'conditional')
            elif isinstance(n, ast.If):
                t = n.test
                if (isinstance(t, ast.Name) and t.id == 'TYPE_CHECKING') or \
                        (isinstance(t, ast.Attribute) and t.attr == 'TYPE_CHECKING'):
                    visit(n.orelse, 'conditional')
                    continue
                visit(n.body, 'conditional')
                visit(n.orelse, 'conditional')
            elif isinstance(n, (ast.With, ast.For, ast.While, ast.AsyncWith, ast.AsyncFor)):
                visit(n.body, 'conditional')
            elif isinstance(n, ast.ClassDef):
                visit(n.body, kind)
    visit(tree.body, 'hard')
    return out


def audit_import_tree(src, pkgs, roots):
    """src: dir containing the `electrum` package. Follows electrum.* imports from `roots`."""
    avail = top_level_names(pkgs)

    def find(mod):
        base = os.path.join(src, *mod.split('.'))
        if os.path.isfile(base + '.py'):
            return base + '.py', False
        if os.path.isfile(os.path.join(base, '__init__.py')):
            return os.path.join(base, '__init__.py'), True
        return None, False

    seen, queue, third = set(), list(roots), {}
    while queue:
        mod = queue.pop()
        if mod in seen:
            continue
        seen.add(mod)
        path, is_pkg = find(mod)
        if path is None:
            continue
        try:
            tree = ast.parse(open(path, encoding='utf-8').read())
        except SyntaxError as e:
            err(f"{path}: syntax error: {e}")
            continue
        pkg = mod if is_pkg else mod.rpartition('.')[0]
        # importing electrum.a.b imports its parent packages first
        parts = mod.split('.')
        for i in range(1, len(parts)):
            queue.append('.'.join(parts[:i]))
        for target, kind in module_level_imports(tree, pkg, is_pkg):
            sub = kind.startswith('sub:')
            kind = kind[4:] if sub else kind
            top = target.split('.')[0]
            if top == 'electrum':
                if find(target)[0]:
                    queue.append(target)
            elif sub:
                continue
            elif top in STD or top == '__future__':
                continue
            else:
                third.setdefault(top, []).append((mod, kind))
    missing_hard = []
    for top, uses in sorted(third.items()):
        if top in avail:
            continue
        kinds = {k for _m, k in uses}
        where = sorted({m for m, _k in uses})[:3]
        if 'hard' in kinds:
            missing_hard.append(top)
            err(f"import tree: '{top}' is imported unconditionally by {where} but is not in app_packages")
        else:
            warn(f"import tree: optional/conditional '{top}' not installed (used by {where})")
    print(f"  electrum modules traced: {len(seen)}; third-party modules referenced: {len(third)}")
    return missing_hard


def audit_crypto(pkgs, app=None):
    names = top_level_names(pkgs)
    have_cd = 'Cryptodome' in names
    have_cg = 'cryptography' in names
    if not (have_cd or have_cg):
        err("neither pycryptodomex (Cryptodome) nor cryptography is installed")
        return
    print(f"  crypto backends present: Cryptodome={have_cd} cryptography={have_cg}")
    if app and have_cg:
        stub = os.path.join(app, 'app_packages', 'cryptography', 'hazmat', 'bindings', '_rust.abi3.fwork')
        if not os.path.isfile(stub):
            err("cryptography is installed but its Rust extension stub (_rust.abi3.fwork) is missing")
    if app and have_cd:
        stubs = [p for p in walk_files(os.path.join(app, 'app_packages', 'Cryptodome')) if p.endswith('.fwork')]
        if not stubs:
            err("Cryptodome is installed but has no native-extension stubs (.fwork)")


def _find_cryptography_rust(pkgs, app):
    cands = [os.path.join(pkgs, 'cryptography', 'hazmat', 'bindings', '_rust.abi3.so')]
    if app:
        cands.append(os.path.join(app, 'Frameworks', 'cryptography.hazmat.bindings._rust.framework',
                                  'cryptography.hazmat.bindings._rust'))
    return next((c for c in cands if os.path.isfile(c)), None)


def audit_backend_versions(pkgs, src, app=None):
    """cryptography must stay byte-for-byte as shipped (its Rust extension compares the exact
    __version__ string, e.g. b'47.0.0.dev1'). Instead Electrum's own version parsing must tolerate
    '.devN': electrum.util.versiontuple and electrum_aionostr (patched at build time)."""
    about = os.path.join(pkgs, 'cryptography', '__about__.py')
    if os.path.isfile(about):
        text = open(about, errors='replace').read()
        m = re.search(r'^__version__\s*=\s*["\']([^"\']+)["\']', text, re.M)
        if 'iOS build' in text or 'iOS patch' in text:
            err("cryptography/__about__.py was modified: its Rust extension would reject the changed "
                "version. Leave cryptography untouched and patch electrum_aionostr instead")
        rust = _find_cryptography_rust(pkgs, app)
        if m and rust:
            if m.group(1).encode() not in open(rust, 'rb').read():
                warn(f"cryptography.__version__ {m.group(1)!r} not found as a string in its Rust extension "
                     "(cannot confirm they match)")
    util_py = os.path.join(src, 'electrum', 'util.py')
    if os.path.isfile(util_py) and 'invalid version string' not in open(util_py, errors='replace').read():
        err("electrum/util.py: versiontuple() is not tolerant of '.devN' suffixes; electrum.crypto would "
            "treat cryptography 47.0.0.dev1 as not installed")
    pkg = os.path.join(pkgs, 'electrum_aionostr')
    for p in walk_files(pkg) if os.path.isdir(pkg) else []:
        if not p.endswith('.py'):
            continue
        t = open(p, errors='replace').read()
        if ('versiontuple(' in t or 'tuple(map(int' in t) and '_ios_versiontuple' not in t:
            err(f"electrum_aionostr/{os.path.relpath(p, pkg)}: unpatched version parsing "
                "(scripts/patch_electrum_aionostr.py)")


def audit_tls_bundle(pkgs):
    ca = os.path.join(pkgs, 'certifi', 'cacert.pem')
    if not os.path.isfile(ca) or os.path.getsize(ca) < 100_000:
        err("certifi/cacert.pem is missing or truncated: TLS to Electrum servers would fail "
            "with SSLCertVerificationError")


def audit_runtime_layout(app):
    py = os.path.join(app, 'python', 'lib')
    pyver = next((d for d in sorted(os.listdir(py)) if d.startswith('python3')), None) if os.path.isdir(py) else None
    if not pyver:
        err("python/lib/python3.x (stdlib) is missing from the bundle")
        return
    std = os.path.join(py, pyver)
    for rel in ('os.py', 'ssl.py', 'encodings/__init__.py', 'asyncio/__init__.py', 'sqlite3/__init__.py',
                'json/__init__.py', 'http/client.py'):
        if not os.path.isfile(os.path.join(std, rel)):
            err(f"python/lib/{pyver}/{rel} is missing")
    dyn = os.path.join(std, 'lib-dynload')
    for mod in ('_ssl', '_socket', '_asyncio', '_sqlite3', '_hashlib', 'select'):
        if not any(f.startswith(mod + '.') and f.endswith('.fwork') for f in
                   (os.listdir(dyn) if os.path.isdir(dyn) else [])):
            err(f"stdlib extension {mod} has no .fwork stub in lib-dynload")
    for rel in ('app/electrum/gui/ios_bridge/bootstrap.py', 'app/electrum/gui/ios_bridge/preflight.py',
                'app/electrum/gui/ios_bridge/server.py', 'app/electrum/__init__.py'):
        if not os.path.isfile(os.path.join(app, rel)):
            err(f"{rel} is missing from the bundle")
    plist = os.path.join(app, 'Info.plist')
    if os.path.isfile(plist):
        with open(plist, 'rb') as fh:
            pl = plistlib.load(fh)
        for k in ('CFBundleIdentifier', 'CFBundleExecutable'):
            if not pl.get(k):
                err(f"Info.plist: {k} missing")
        if not pl.get('MinimumOSVersion'):
            warn("Info.plist: MinimumOSVersion missing")
        if 'arm64' not in (pl.get('UIRequiredDeviceCapabilities') or []):
            warn("Info.plist: UIRequiredDeviceCapabilities does not list arm64")
    else:
        err("Info.plist missing")


def audit_ecc_patch(pkgs):
    p = os.path.join(pkgs, 'electrum_ecc', 'ecc_fast.py')
    if not os.path.isfile(p) or 'iOS patch' not in open(p).read():
        err("electrum_ecc/ecc_fast.py is not patched for iOS (scripts/patch_electrum_ecc.py)")


def audit_ios_bridge(src):
    for f in ('bootstrap.py', 'preflight.py', 'server.py'):
        if not os.path.isfile(os.path.join(src, 'electrum', 'gui', 'ios_bridge', f)):
            err(f"electrum/gui/ios_bridge/{f} is missing from the app (the native runner needs it)")


# ----------------------------------------------------------------------------- main
ROOTS = ['electrum', 'electrum.gui.ios_bridge.server', 'electrum.daemon', 'electrum.simple_config',
         'electrum.commands', 'electrum.storage', 'electrum.network', 'electrum.lnworker']


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--app')
    ap.add_argument('--packages')
    ap.add_argument('--src')
    a = ap.parse_args()
    if a.app:
        app = os.path.abspath(a.app)
        pkgs, src = os.path.join(app, 'app_packages'), os.path.join(app, 'app')
        print(f"== auditing {app}")
        audit_bundle_macho_and_layout(app)
    elif a.packages and a.src:
        app, pkgs, src = None, os.path.abspath(a.packages), os.path.abspath(a.src)
        print(f"== auditing packages {pkgs}")
        audit_packages_macho(pkgs)
    else:
        ap.error("use --app APP  or  --packages DIR --src DIR")
    audit_requirements(pkgs)
    audit_import_tree(src, pkgs, ROOTS)
    audit_crypto(pkgs, app)
    audit_backend_versions(pkgs, src, app)
    audit_tls_bundle(pkgs)
    if app:
        audit_runtime_layout(app)
    audit_ecc_patch(pkgs)
    audit_ios_bridge(src)

    for w in warnings:
        print(f"WARN  {w}")
    for e in errors:
        print(f"ERROR {e}")
        if os.environ.get('GITHUB_ACTIONS'):
            print(f"::error::{e[:900]}")
    summary = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary:
        with open(summary, 'a') as fh:
            fh.write(f"### iOS bundle audit\n- errors: {len(errors)}\n- warnings: {len(warnings)}\n")
            for e in errors:
                fh.write(f"- :x: {e}\n")
    print(f"== {len(errors)} error(s), {len(warnings)} warning(s)")
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
