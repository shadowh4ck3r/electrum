"""Starts an in-process Electrum daemon for the iOS app.

Called from the embedded interpreter:
    electrum.gui.ios_bridge.server.main(data_dir)

It blocks until the daemon stops. Connection details (random port, random
password) are written to <data_dir>/rpc_info.json (mode 0600) for the Swift
side to read; the socket only listens on 127.0.0.1.
"""
import shutil
import json
import os
import secrets
import socket
from typing import Optional

RPC_INFO_FILENAME = 'rpc_info.json'


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def _write_private_json(path: str, obj: dict) -> None:
    tmp = path + '.tmp'
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w') as f:
        json.dump(obj, f)
    os.replace(tmp, path)


def _make_inspect_wallet(wallets_dir: str):
    from electrum.storage import WalletStorage
    from electrum.util import UserFacingException

    async def ios_inspect_wallet(path: str) -> dict:
        """Tell the UI whether an imported wallet file needs a password."""
        real = os.path.realpath(path)
        if os.path.commonpath([real, os.path.realpath(wallets_dir)]) != os.path.realpath(wallets_dir):
            raise UserFacingException("wallet must live inside the app's wallets folder")
        if not os.path.exists(real):
            raise UserFacingException("wallet file not found")
        try:
            storage = WalletStorage(real)
        except Exception as e:
            raise UserFacingException(f"not a valid Electrum wallet file: {e}") from e
        return {
            'path': real,
            'encrypted': storage.is_encrypted(),
            'encrypted_with_hw_device': storage.is_encrypted_with_hw_device(),
        }

    return ios_inspect_wallet


def main(data_dir: str, testnet: bool = False, server: Optional[str] = None) -> None:
    from electrum import constants, util
    if testnet:
        constants.BitcoinTestnet.set_as_network()
    from electrum.simple_config import SimpleConfig
    from electrum.logging import configure_logging
    from electrum import daemon

    os.makedirs(data_dir, mode=0o700, exist_ok=True)
    shutil.rmtree(os.path.join(data_dir, 'backups'), ignore_errors=True)  # transient share copies of wallet files
    wallets_dir = os.path.join(data_dir, 'wallets')
    os.makedirs(wallets_dir, mode=0o700, exist_ok=True)

    port = _free_port()
    user = 'ios'
    password = secrets.token_urlsafe(32)
    options = {
        'electrum_path': data_dir,
        'rpchost': '127.0.0.1',
        'rpcport': port,
        'rpcsock': 'tcp',
        'rpcuser': user,
        'rpcpassword': password,
    }
    if server:
        options['server'] = server
    config = SimpleConfig(options)
    configure_logging(config)

    loop, stop_loop, loop_thread = util.create_and_start_event_loop()
    d = daemon.Daemon(config, listen_jsonrpc=True, only_minimal_jsonrpc=False)
    d.commands_server.register_method('ios_inspect_wallet', _make_inspect_wallet(wallets_dir))
    # all other ios_* RPCs (status, history, tx details, RBF/CPFP, coins, network, console, ...)
    from . import methods
    methods.register_all(d.commands_server, methods.IOSBridge(d, loop, wallets_dir))

    # Defence in depth: the app needs only these stock Electrum commands. Everything else (getprivatekeys,
    # password, payto, broadcast, run_cmdline, gui, ...) is removed so a leaked RPC credential cannot use it.
    allowed = {'ping', 'load_wallet', 'close_wallet', 'create', 'restore', 'getseed'}
    methods_map = d.commands_server._methods
    for name in [n for n in methods_map if not n.startswith('ios_') and n not in allowed]:
        del methods_map[name]

    _write_private_json(os.path.join(data_dir, RPC_INFO_FILENAME),
                        {'port': port, 'user': user, 'password': password})
    try:
        d.run_daemon()
    finally:
        stop_loop()
        loop_thread.join(timeout=5)
