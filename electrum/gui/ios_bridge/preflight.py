"""On-device dependency preflight for the iOS app.

Standalone on purpose (stdlib only, no `electrum` imports): it is executed *before* importing
electrum, because electrum/__init__.py pulls in the whole wallet stack and stops at the first
missing module with an error that hides the real cause (e.g. crypto.py swallows the actual
exception of a failing `import cryptography`).

run() imports and exercises every native/third-party dependency, collecting ALL failures with
their real error messages, so a single launch tells us everything that is wrong.
"""
import importlib
import sys
import traceback

# (module, critical)
MODULES = [
    # stdlib extension modules that Electrum needs and that live in frameworks on iOS
    ('_ssl', True), ('ssl', True), ('_socket', True), ('select', True), ('_asyncio', True),
    ('_sqlite3', True), ('sqlite3', True), ('_ctypes', True), ('ctypes', True), ('zlib', True),
    ('_hashlib', True), ('_json', True), ('_struct', True), ('_decimal', True), ('_bz2', False),
    ('_lzma', False), ('pyexpat', False),
    # third-party (pure + native)
    ('_cffi_backend', False), ('cffi', False),
    ('multidict', True), ('yarl', True), ('frozenlist', True), ('propcache', True),
    ('aiosignal', True), ('aiohappyeyeballs', True), ('attr', True),
    ('aiohttp', True), ('aiorpcx', True), ('python_socks', True), ('aiohttp_socks', True),
    ('certifi', True), ('idna', True), ('dns.resolver', True), ('jsonpatch', True),
    ('jsonpointer', True), ('qrcode', False), ('packaging', False),
    ('electrum_ecc', True), ('electrum_aionostr', True), ('electrum_aionostr.crypto_aes', True),
]


def _why(e: BaseException) -> str:
    s = f"{type(e).__name__}: {e}"
    extra = []
    for attr in ('name', 'path'):
        v = getattr(e, attr, None)
        if v:
            extra.append(f"{attr}={v}")
    if extra:
        s += "  [" + ", ".join(extra) + "]"
    return s[:700]


def _try_import(name):
    try:
        importlib.import_module(name)
        return None
    except BaseException as e:  # noqa
        return _why(e)


def _versiontuple(v):  # identical to electrum.util.versiontuple / electrum_aionostr.crypto_aes
    return tuple(map(int, (v.split("."))))


def _check_cryptography():
    """Same imports as electrum/crypto.py, then actually use them."""
    import cryptography  # noqa
    try:
        _versiontuple(cryptography.__version__)
    except Exception as e:
        raise RuntimeError(f"cryptography.__version__={cryptography.__version__!r} breaks Electrum's "
                           f"versiontuple(): {e}")
    from cryptography import exceptions  # noqa
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    from cryptography.hazmat.backends import default_backend
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    ct = ChaCha20Poly1305(bytes(32)).encrypt(bytes(12), b"x", None)
    assert len(ct) == 17
    enc = Cipher(algorithms.AES(bytes(16)), modes.CBC(bytes(16)), backend=default_backend()).encryptor()
    assert len(enc.update(bytes(16))) == 16
    return f"cryptography {cryptography.__version__}"


def _check_cryptodome():
    import Cryptodome
    _versiontuple(Cryptodome.__version__)
    from Cryptodome.Cipher import AES, ChaCha20_Poly1305
    c = ChaCha20_Poly1305.new(key=bytes(32), nonce=bytes(12))
    c.encrypt_and_digest(b"x")
    AES.new(bytes(16), AES.MODE_CBC, bytes(16)).encrypt(bytes(16))
    return f"Cryptodome {Cryptodome.__version__}"


def _check_ecc():
    import electrum_ecc as ecc
    key = ecc.ECPrivkey(bytes([1]) * 32)
    pub = key.get_public_key_bytes(compressed=True)
    assert len(pub) == 33
    return "electrum_ecc ok (libsecp256k1 loaded)"


def run():
    """-> (ok: bool, report: str)"""
    lines, ok = [], True
    lines.append(f"python {sys.version.split()[0]} platform={sys.platform}")
    for name, critical in MODULES:
        why = _try_import(name)
        if why is None:
            continue
        tag = "FAIL" if critical else "warn"
        lines.append(f"{tag} import {name}: {why}")
        if critical:
            ok = False
    backends = []
    for label, fn in (("cryptography", _check_cryptography), ("pycryptodomex", _check_cryptodome)):
        try:
            backends.append(fn())
        except BaseException as e:  # noqa
            tb = traceback.extract_tb(e.__traceback__)
            where = f" @ {tb[-1].filename.split('/')[-1]}:{tb[-1].lineno}" if tb else ""
            lines.append(f"FAIL {label}: {_why(e)}{where}")
    if backends:
        lines.append("crypto backend OK: " + "; ".join(backends))
    else:
        lines.append("FAIL no working crypto backend (need cryptography or pycryptodomex)")
        ok = False
    try:
        lines.append(_check_ecc())
    except BaseException as e:  # noqa
        lines.append(f"FAIL electrum_ecc: {_why(e)}")
        ok = False
    lines.append("PREFLIGHT " + ("OK" if ok else "FAILED"))
    return ok, "\n".join(lines)
