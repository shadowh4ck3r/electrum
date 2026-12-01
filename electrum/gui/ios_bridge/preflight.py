"""On-device dependency preflight for the iOS app.

Standalone on purpose (stdlib only, no `electrum` imports): it is executed *before* importing
electrum, because electrum/__init__.py pulls in the whole wallet stack and stops at the first
missing module with an error that hides the real cause (e.g. crypto.py swallows the actual
exception of a failing `import cryptography`).

run() imports and exercises every native/third-party dependency, collecting ALL failures with
their real error messages, so a single launch tells us everything that is wrong.
"""
import importlib
import os
import re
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


def _versiontuple(v):  # same semantics as the (iOS-tolerant) electrum.util.versiontuple
    parts = []
    for p in str(v).split("."):
        m = re.match(r"\d+", p)
        if m is None:
            break
        parts.append(int(m.group(0)))
        if m.end() != len(p):
            break
    if not parts:
        raise ValueError(f"invalid version string: {v!r}")
    return tuple(parts)


def _check_cryptography():
    """Same imports as electrum/crypto.py, then actually use them."""
    import cryptography  # noqa
    try:
        _versiontuple(cryptography.__version__)
    except Exception as e:
        raise RuntimeError(f"cryptography.__version__={cryptography.__version__!r} not parseable: {e}")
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


def _check_tls():
    """A CA bundle must load and be non-trivial, both explicitly (interface.py uses certifi.where())
    and through OpenSSL's default lookup (aiohttp / exchange rates use SSL_CERT_FILE)."""
    import ssl
    import certifi
    path = certifi.where()
    if not os.path.isfile(path):
        raise RuntimeError(f"certifi bundle missing: {path}")
    n = ssl.create_default_context(cafile=path).cert_store_stats().get("x509_ca", 0)
    if n < 50:
        raise RuntimeError(f"only {n} CA certificates loaded from {path}")
    env = os.environ.get("SSL_CERT_FILE")
    if not env or not os.path.isfile(env):
        raise RuntimeError(f"SSL_CERT_FILE is not set to an existing file (got {env!r})")
    m = ssl.create_default_context().cert_store_stats().get("x509_ca", 0)
    if m < 50:
        raise RuntimeError(f"default SSL context found only {m} CA certificates (SSL_CERT_FILE={env})")
    return f"tls ok ({n} CAs, default context {m})"


def _asyncio_diag():
    import asyncio
    accel = "C _asyncio" if sys.modules.get("_asyncio") is not None else "pure-python"
    return (f"Task={asyncio.Task.__module__}, current_task={getattr(asyncio.current_task, '__module__', '?')}, "
            f"accelerator={accel}")


def _check_event_loop():
    """Electrum runs its asyncio loop in a worker thread (util.create_and_start_event_loop) and all
    its work runs as Tasks (run_coroutine_threadsafe). Do the same here: asyncio.run() in a worker
    thread, so every step below executes inside a real Task, and report *which* step fails."""
    import asyncio
    import socket
    import threading
    if "uvloop" in sys.modules:
        raise RuntimeError("uvloop is loaded; it is not supported on iOS")
    out, stage = {}, ["start"]

    async def probe():
        stage[0] = "current_task"
        if asyncio.current_task() is None:
            raise RuntimeError("asyncio.current_task() is None inside a running Task")
        stage[0] = "sleep"
        await asyncio.sleep(0)
        stage[0] = "socket I/O"
        a, b = socket.socketpair()
        try:
            r, w = await asyncio.open_connection(sock=a)
            b.sendall(b"x")
            if await r.readexactly(1) != b"x":
                raise RuntimeError("socket round-trip returned wrong data")
            w.close()
        finally:
            b.close()
        stage[0] = "executor"
        await asyncio.get_running_loop().run_in_executor(None, lambda: None)
        stage[0] = "asyncio.timeout (no expiry)"
        async with asyncio.timeout(5):
            await asyncio.sleep(0)
        stage[0] = "asyncio.timeout (expiry)"
        try:
            async with asyncio.timeout(0.05):
                await asyncio.sleep(5)
        except TimeoutError:
            pass
        else:
            raise RuntimeError("asyncio.timeout did not expire")
        stage[0] = "wait_for"
        await asyncio.wait_for(asyncio.sleep(0), 5)

    def work():
        try:
            asyncio.run(probe())
        except BaseException as e:  # noqa
            out["err"] = e

    t = threading.Thread(target=work)
    t.start()
    t.join(20)
    if t.is_alive():
        raise RuntimeError(f"asyncio probe hung in worker thread during '{stage[0]}'")
    if "err" in out:
        e = out["err"]
        raise RuntimeError(f"{type(e).__name__}: {e} (during '{stage[0]}'; {_asyncio_diag()})") from e
    return f"asyncio worker-thread loop ok ({_asyncio_diag()})"


ASYNCIO_NOTE = None


def ensure_asyncio():
    """Call BEFORE anything else imports asyncio (aiohttp, electrum, ...). If the probe fails with the
    C accelerator (`_asyncio`), retry on asyncio's pure-Python Task/Future, which is fully supported,
    and keep that choice for the whole process. Sets ASYNCIO_NOTE for the report."""
    global ASYNCIO_NOTE
    try:
        _check_event_loop()
        return
    except BaseException as e:  # noqa
        first = _why(e)
    if sys.modules.get("_asyncio", 0) is None or any(m in sys.modules for m in ("aiohttp", "aiorpcx", "electrum")):
        return  # too late to switch (or already switched): run() will report the failure

    def is_asyncio(n):
        return n == "asyncio" or n.startswith("asyncio.")

    saved = sys.modules.get("_asyncio")
    stale = {n: m for n, m in sys.modules.items() if is_asyncio(n)}
    for n in stale:
        del sys.modules[n]
    sys.modules["_asyncio"] = None  # makes `import _asyncio` fail -> asyncio uses its Python classes
    try:
        _check_event_loop()
    except BaseException:  # noqa  # did not help: restore the original state so the report is accurate
        for n in [n for n in sys.modules if is_asyncio(n)]:
            del sys.modules[n]
        sys.modules.update(stale)
        if saved is not None:
            sys.modules["_asyncio"] = saved
        else:
            sys.modules.pop("_asyncio", None)
        return
    ASYNCIO_NOTE = f"note: C _asyncio failed ({first}); running on pure-Python asyncio"


def run():
    """-> (ok: bool, report: str)"""
    lines, ok = [], True
    lines.append(f"python {sys.version.split()[0]} platform={sys.platform}")
    if ASYNCIO_NOTE:
        lines.append(ASYNCIO_NOTE)
    for name, critical in MODULES:
        if name == "_asyncio" and sys.modules.get("_asyncio", 0) is None:
            continue  # blocked on purpose by ensure_asyncio()
        why = _try_import(name)
        if why is None:
            continue
        tag = "FAIL" if critical else "warn"
        lines.append(f"{tag} import {name}: {why}")
        if critical:
            ok = False
    backends, unavailable = [], []
    for label, fn in (("cryptography", _check_cryptography), ("pycryptodomex", _check_cryptodome)):
        try:
            backends.append(fn())
        except BaseException as e:  # noqa
            tb = traceback.extract_tb(e.__traceback__)
            where = f" @ {tb[-1].filename.split('/')[-1]}:{tb[-1].lineno}" if tb else ""
            unavailable.append((label, f"{_why(e)}{where}"))
    if backends:
        lines.append("crypto backend OK: " + "; ".join(backends))
        for label, why in unavailable:  # Electrum needs only ONE backend
            lines.append(f"note: {label} not used ({why})")
    else:
        for label, why in unavailable:
            lines.append(f"FAIL {label}: {why}")
        lines.append("FAIL no working crypto backend (need cryptography or pycryptodomex)")
        ok = False
    try:
        lines.append(_check_ecc())
    except BaseException as e:  # noqa
        lines.append(f"FAIL electrum_ecc: {_why(e)}")
        ok = False
    for label, fn, critical in (("tls", _check_tls, True), ("asyncio", _check_event_loop, True)):
        try:
            lines.append(fn())
        except BaseException as e:  # noqa
            lines.append(f"{'FAIL' if critical else 'warn'} {label}: {_why(e)}")
            ok = ok and not critical
    lines.append("PREFLIGHT " + ("OK" if ok else "FAILED"))
    return ok, "\n".join(lines)
