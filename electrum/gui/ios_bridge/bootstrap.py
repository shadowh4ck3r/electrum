"""Entry point executed by the Objective-C runner (via runpy, so it does not import `electrum`
before the preflight has run)."""
import importlib.util
import os


def run(data_dir: str) -> None:
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location("ios_preflight", os.path.join(here, "preflight.py"))
    pf = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(pf)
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
