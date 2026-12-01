"""Entry point executed by the Objective-C runner (via runpy, so it does not import `electrum`
before the preflight has run)."""
import importlib.util
import os
import sys
import tempfile


def _bundle_root() -> str:
    # <App>.app/app/electrum/gui/ios_bridge/bootstrap.py -> <App>.app
    p = os.path.abspath(__file__)
    for _ in range(5):
        p = os.path.dirname(p)
    return p


def _find_ca_bundle():
    try:
        import certifi
        p = certifi.where()
        if os.path.isfile(p):
            return p
    except Exception:  # noqa
        pass
    for base in sys.path:
        p = os.path.join(base, "certifi", "cacert.pem")
        if os.path.isfile(p):
            return p
    return None


def prepare_environment(data_dir: str) -> None:
    """Everything Electrum writes must live in the app's writable container (never in the
    read-only .app bundle, never in a desktop-style ~/.electrum), and TLS must find a CA bundle
    (iOS has no system OpenSSL cert dir)."""
    root = os.path.realpath(_bundle_root())
    real = os.path.realpath(data_dir)
    if real == root or real.startswith(root + os.sep):
        raise RuntimeError(f"data dir {data_dir!r} is inside the read-only app bundle {root!r}")
    os.makedirs(data_dir, mode=0o700, exist_ok=True)
    probe = os.path.join(data_dir, ".write_test")
    with open(probe, "w") as f:  # fails loudly (with the real errno) if the container is not writable
        f.write("ok")
    os.unlink(probe)
    # electrum.util.user_dir() consults ELECTRUMDIR before falling back to $HOME/.electrum
    os.environ["ELECTRUMDIR"] = data_dir
    tmp = os.environ.get("TMPDIR")
    if not tmp or not os.access(tmp, os.W_OK):
        tmp = os.path.join(data_dir, "tmp")
        os.makedirs(tmp, mode=0o700, exist_ok=True)
        os.environ["TMPDIR"] = tmp
        tempfile.tempdir = None
    ca = _find_ca_bundle()
    if ca is None:
        raise RuntimeError("certifi CA bundle (cacert.pem) is missing from the app bundle: TLS to "
                           "Electrum servers / exchange-rate APIs would fail")
    # picked up by ssl.create_default_context() (aiohttp, fx rates) via OpenSSL
    os.environ["SSL_CERT_FILE"] = ca
    os.environ.pop("SSL_CERT_DIR", None)


def run(data_dir: str) -> None:
    here = os.path.dirname(os.path.abspath(__file__))
    prepare_environment(data_dir)
    spec = importlib.util.spec_from_file_location("ios_preflight", os.path.join(here, "preflight.py"))
    pf = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(pf)
    pf.ensure_asyncio()  # must run before aiohttp/electrum import asyncio
    ok, report = pf.run()
    try:
        with open(os.path.join(data_dir, "preflight.log"), "w") as f:
            f.write(report + "\n")
    except OSError:
        pass
    if not ok:
        raise RuntimeError("Preflight found broken or missing components:\n" + report)
    import electrum.gui.ios_bridge.server as server
    server.main(data_dir)
