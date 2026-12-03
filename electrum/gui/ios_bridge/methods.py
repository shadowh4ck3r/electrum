"""Extra JSON-RPC methods ("ios_*") used by the SwiftUI front end.

Threading model
---------------
* The JSON-RPC server runs on the daemon's asyncio loop. Swift talks to it with async URLSession
  calls, so the SwiftUI main thread is never blocked.
* Every method here is a coroutine. Anything that touches wallet state synchronously (building and
  signing transactions, password KDFs, address listing, label import ...) is pushed to ONE dedicated
  worker thread (`_run`), which (a) keeps the asyncio loop free for the network stack and (b)
  serialises wallet access so two RPCs never mutate a wallet concurrently.
* Network calls (`broadcast_transaction`, `set_parameters`, ...) are awaited directly on the loop.
"""
import asyncio
import base64
import collections
import concurrent.futures
import contextlib
import functools
import inspect
import io
import json
import os
import platform
import shutil
import sys
import time
import traceback
from decimal import Decimal
from typing import Any, Callable, Optional

import electrum_ecc as ecc
from electrum import bitcoin, constants
from electrum.bitcoin import is_address
from electrum.fee_policy import FeePolicy, FEE_ETA_TARGETS
from electrum.transaction import PartialTransaction, PartialTxOutput, Transaction, tx_from_any
from electrum.util import UserFacingException, InvalidPassword, bfh, block_explorer_URL

RECEIVE_EXPIRY_CHOICES = {  # label -> seconds (0 == never)
    "10 mins": 600, "1 hour": 3600, "1 day": 86400, "1 week": 604800, "Never": 0,
}
BASE_UNITS = ("BTC", "mBTC", "bits", "sat")


class IOSBridge:
    def __init__(self, daemon, loop: asyncio.AbstractEventLoop, wallets_dir: str):
        self.daemon = daemon
        self.loop = loop
        self.config = daemon.config
        self.wallets_dir = os.path.realpath(wallets_dir)
        # single worker => serialised, off-loop wallet access
        self._pool = concurrent.futures.ThreadPoolExecutor(max_workers=1, thread_name_prefix="ios-wallet")
        self._console_ns = {}  # persistent console globals, per wallet path
        self._console_armed_until = 0.0  # debug console is locked until the user unlocks it in the UI
        # transaction events for local notifications (Swift polls `ios_poll_events`)
        self._events = collections.deque(maxlen=500)
        self._event_seq = 0
        self._register_event_callbacks()

    # ------------------------------------------------------------------ helpers
    async def _run(self, fn: Callable, *args, **kwargs):
        return await self.loop.run_in_executor(self._pool, lambda: fn(*args, **kwargs))

    @property
    def network(self):
        return self.daemon.network

    def _wallet(self, path: str):
        w = self.daemon.get_wallet(path)
        if w is None:
            raise UserFacingException("wallet is not loaded")
        return w

    def _tx(self, wallet, txid: str) -> Transaction:
        tx = wallet.db.get_transaction(txid)
        if tx is None:
            raise UserFacingException("unknown transaction")
        return tx

    @staticmethod
    def _pw(password: Optional[str]) -> Optional[str]:
        return password or None

    def _fee_policy_for_rate(self, sat_per_vb) -> FeePolicy:
        rate = Decimal(str(sat_per_vb))
        if rate <= 0:
            raise UserFacingException("fee rate must be positive")
        return FeePolicy(f"feerate:{int(rate * 1000)}")

    def _explorer(self, kind: str, item: str) -> Optional[str]:
        try:
            return block_explorer_URL(self.config, kind, item)
        except Exception:
            return None

    # ------------------------------------------------------------------ status / header
    async def ios_status(self, path: str) -> dict:
        def work():
            w = self._wallet(path)
            net = self.network
            c, u, x = w.get_balance()
            lightning = None
            if w.has_lightning():
                with contextlib.suppress(Exception):
                    lightning = int(w.lnworker.get_balance()) if hasattr(w.lnworker, 'get_balance') else None
            fx = self.daemon.fx
            fx_on = bool(fx and fx.is_enabled())
            rate = None
            if fx_on:
                r = fx.exchange_rate()
                if r is not None and r == r:  # not NaN
                    rate = str(r)
            server = None
            server_height = 0
            connected = False
            if net:
                connected = net.is_connected()
                iface = net.interface
                server = iface.server.to_friendly_name() if iface else None
                server_height = net.get_server_height()
            return {
                'wallet_name': os.path.basename(w.storage.path) if w.storage else '',
                'wallet_type': w.wallet_type,
                'connected': connected,
                'connecting': bool(net and net.is_connecting()),
                'synced': bool(w.is_up_to_date()),
                'server': server,
                'height': net.get_local_height() if net else w.adb.get_local_height(),
                'server_height': server_height,
                'confirmed_sat': int(c), 'unconfirmed_sat': int(u), 'unmatured_sat': int(x),
                'lightning_sat': lightning,
                'fiat_enabled': fx_on,
                'fiat_ccy': fx.get_currency() if fx_on else None,
                'fiat_rate': rate,
                'base_unit': self.config.get_base_unit(),
                'watching_only': w.is_watching_only(),
                'has_lightning': w.has_lightning(),
                'testnet': constants.net.TESTNET,
            }
        return await self._run(work)

    # ------------------------------------------------------------------ history / tx details
    async def ios_history(self, path: str) -> list:
        def work():
            w = self._wallet(path)
            fx = self.daemon.fx
            fx_on = bool(fx and fx.is_enabled())
            items = w.get_onchain_history()
            out = []
            for it in items.values():
                d = it.to_dict()
                mi = it.tx_mined_status
                fiat = None
                if fx_on:
                    with contextlib.suppress(Exception):
                        f = w.get_tx_item_fiat(tx_hash=it.txid, amount_sat=it.amount_sat, fx=fx, tx_fee=it.fee_sat)
                        fiat = f.get('fiat_value')
                        fiat = str(fiat) if fiat is not None else None
                out.append({
                    'txid': it.txid,
                    'amount_sat': it.amount_sat,
                    'fee_sat': it.fee_sat,
                    'balance_sat': it.balance_sat,
                    'height': mi.height(),
                    'confirmations': mi.conf or 0,
                    'timestamp': mi.timestamp,
                    'label': it.label or '',
                    'incoming': it.amount_sat > 0,
                    'fiat': fiat,
                    'status_str': ('Unconfirmed' if mi.height() <= 0 else f"{mi.conf or 0} confirmations"),
                })
            out.sort(key=lambda x: (x['height'] if x['height'] > 0 else 10**9, x['timestamp'] or 0), reverse=True)
            return out
        return await self._run(work)

    async def ios_tx_details(self, path: str, txid: str) -> dict:
        def work():
            w = self._wallet(path)
            tx = self._tx(w, txid)
            info = w.get_tx_info(tx)
            mi = info.tx_mined_status
            fee = info.fee
            size = tx.estimated_size()
            vsize = size
            fee_rate = (Decimal(fee) / Decimal(vsize)) if (fee is not None and vsize) else None
            inputs = []
            for txin in tx.inputs():
                addr = w.adb.get_txin_address(txin)
                inputs.append({
                    'prevout': txin.prevout.to_str(),
                    'address': addr,
                    'value_sat': w.adb.get_txin_value(txin, address=addr),
                    'is_mine': bool(addr and w.is_mine(addr)),
                })
            outputs = [{'address': o.address, 'value_sat': o.value, 'is_mine': bool(o.address and w.is_mine(o.address)),
                        'is_change': bool(o.address and w.is_change(o.address))}
                       for o in tx.outputs()]
            # neighbouring blocks, for the "included in block" strip (uses locally stored SPV headers)
            blocks = []
            if mi.height() > 0 and self.network:
                chain = self.network.blockchain()
                for h in (mi.height() - 1, mi.height(), mi.height() + 1):
                    hdr = None
                    with contextlib.suppress(Exception):
                        hdr = chain.read_header(h)
                    blocks.append({'height': h, 'timestamp': hdr.get('timestamp') if hdr else None,
                                   'is_tx_block': h == mi.height()})
            fx = self.daemon.fx
            fiat = None
            if fx and fx.is_enabled():
                with contextlib.suppress(Exception):
                    f = w.get_tx_item_fiat(tx_hash=txid, amount_sat=info.amount or 0, fx=fx, tx_fee=fee)
                    v = f.get('fiat_value')
                    fiat = str(v) if v is not None else None
            can_bump = bool(info.can_bump)
            return {
                'txid': txid,
                'status': info.status,
                'label': info.label,
                'amount_sat': info.amount,
                'fee_sat': fee,
                'fee_rate': str(round(fee_rate, 1)) if fee_rate is not None else None,
                'size': tx.estimated_total_size(),
                'vsize': vsize,
                'height': mi.height(),
                'confirmations': mi.conf or 0,
                'timestamp': mi.timestamp,
                'block_hash': mi.header_hash,
                'blocks': blocks,
                'rbf': tx.is_rbf_enabled(),
                'can_bump': can_bump,
                'can_cpfp': bool(info.can_cpfp),
                'can_cancel': bool(info.can_dscancel),
                'can_broadcast': bool(info.can_broadcast),
                'can_remove': bool(info.can_remove),
                'inputs': inputs,
                'outputs': outputs,
                'hex': tx.serialize(),
                'fiat': fiat,
                'explorer_url': self._explorer('tx', txid),
            }
        return await self._run(work)

    async def ios_set_label(self, path: str, key: str, label: str) -> bool:
        return await self._run(lambda: self._wallet(path).set_label(key, label))

    async def ios_remove_local_tx(self, path: str, txid: str) -> bool:
        def work():
            w = self._wallet(path)
            tx = self._tx(w, txid)
            if not w.get_tx_info(tx).can_remove:
                raise UserFacingException("this transaction cannot be removed")
            w.adb.remove_transaction(txid)
            w.save_db()
            return True
        return await self._run(work)

    # ------------------------------------------------------------------ RBF / CPFP / cancel
    async def _sign_and_maybe_broadcast(self, build: Callable, wallet, password, broadcast: bool) -> dict:
        def work():
            new_tx = build()
            signed = None if wallet.is_watching_only() else wallet.sign_transaction(new_tx, self._pw(password))
            tx = signed or new_tx
            fee = tx.get_fee()
            return tx, fee
        tx, fee = await self._run(work)
        complete = tx.is_complete()
        res = {'txid': tx.txid(), 'complete': complete, 'fee_sat': fee,
               'hex': tx.serialize_as_bytes().hex() if complete else None,
               'psbt': None if complete else base64.b64encode(tx.serialize_as_bytes(force_psbt=True)).decode()}
        if broadcast and complete:
            await self._broadcast_tx(wallet, tx)
            res['broadcast'] = True
        else:
            res['broadcast'] = False
        return res

    async def _broadcast_tx(self, wallet, tx: Transaction):
        if not self.network:
            raise UserFacingException("offline: cannot broadcast")
        await self.network.broadcast_transaction(tx)
        # make the wallet aware of it immediately (shows up as unconfirmed in history)
        await self._run(lambda: (wallet.adb.add_transaction(tx), wallet.save_db()))

    async def ios_bump_fee(self, path: str, txid: str, new_fee_rate: str, password: Optional[str] = None,
                           decrease_payment: bool = False, broadcast: bool = True) -> dict:
        """Replace-by-fee: wraps wallet.bump_fee(...)."""
        w = self._wallet(path)
        from electrum.wallet import BumpFeeStrategy

        def build():
            tx = self._tx(w, txid)
            if not w.get_tx_info(tx).can_bump:
                raise UserFacingException("this transaction cannot be fee-bumped (needs to be unconfirmed, "
                                          "signal RBF and spend coins of this wallet)")
            tx.add_info_from_wallet(w)
            if self.network:
                self.network.run_from_another_thread(tx.add_info_from_network(self.network, ignore_network_issues=True))
            return w.bump_fee(
                tx=tx,
                new_fee_rate=Decimal(str(new_fee_rate)),
                coins=w.get_spendable_coins(None),
                strategy=BumpFeeStrategy.DECREASE_PAYMENT if decrease_payment else BumpFeeStrategy.PRESERVE_PAYMENT)
        return await self._sign_and_maybe_broadcast(build, w, password, broadcast)

    async def ios_cancel_tx(self, path: str, txid: str, new_fee_rate: str, password: Optional[str] = None,
                            broadcast: bool = True) -> dict:
        """Double-spend cancel (RBF back to self): wraps wallet.dscancel(...)."""
        w = self._wallet(path)

        def build():
            tx = self._tx(w, txid)
            if not w.get_tx_info(tx).can_dscancel:
                raise UserFacingException("this transaction cannot be cancelled")
            return w.dscancel(tx=tx, new_fee_rate=Decimal(str(new_fee_rate)))
        return await self._sign_and_maybe_broadcast(build, w, password, broadcast)

    async def ios_cpfp_info(self, path: str, txid: str) -> dict:
        def work():
            w = self._wallet(path)
            tx = self._tx(w, txid)
            if not w.get_tx_info(tx).can_cpfp:
                raise UserFacingException("CPFP is not possible for this transaction")
            parent_fee = w.adb.get_tx_fee(txid) or 0
            parent_vsize = tx.estimated_size()
            child_vsize = 110  # ~1-in/1-out segwit child
            out_value = max((o.value for o in tx.outputs() if o.address and w.is_mine(o.address)), default=0)
            return {'parent_fee_sat': parent_fee, 'parent_vsize': parent_vsize, 'child_vsize': child_vsize,
                    'max_fee_sat': max(out_value - w.dust_threshold() - 1, 0),
                    'parent_fee_rate': str(round(Decimal(parent_fee) / max(parent_vsize, 1), 1))}
        return await self._run(work)

    async def ios_cpfp(self, path: str, txid: str, target_fee_rate: str, password: Optional[str] = None,
                       broadcast: bool = True) -> dict:
        """Child-pays-for-parent: wraps wallet.cpfp(parent, fee). `target_fee_rate` is the desired
        combined (parent+child) package rate in sat/vB; the child fee is derived from it."""
        w = self._wallet(path)

        def build():
            tx = self._tx(w, txid)
            if not w.get_tx_info(tx).can_cpfp:
                raise UserFacingException("CPFP is not possible for this transaction")
            parent_fee = w.adb.get_tx_fee(txid) or 0
            parent_vsize = tx.estimated_size()
            child_vsize = 110
            total = int(Decimal(str(target_fee_rate)) * (parent_vsize + child_vsize))
            child_fee = max(total - parent_fee, child_vsize)  # >= 1 sat/vB for the child
            child = w.cpfp(tx, child_fee)
            if child is None:
                raise UserFacingException("could not construct CPFP transaction")
            return child
        return await self._sign_and_maybe_broadcast(build, w, password, broadcast)

    # ------------------------------------------------------------------ send
    async def ios_fee_info(self) -> dict:
        net = self.network
        etas = []
        mempool_ok = False
        if net:
            for i, target in enumerate(FEE_ETA_TARGETS):
                kb = net.fee_estimates.eta_to_fee(i)
                if kb is not None:
                    etas.append({'blocks': target if i < len(FEE_ETA_TARGETS) - 1 else 1,
                                 'sat_per_vb': round(kb / 1000, 1)})
            mempool_ok = net.has_fee_mempool()
        return {'etas': etas, 'mempool': mempool_ok, 'min_relay': 1.0}

    async def ios_list_coins(self, path: str) -> list:
        def work():
            w = self._wallet(path)
            height = w.adb.get_local_height()
            out = []
            for u in w.get_utxos():
                h = u.block_height
                conf = (height - h + 1) if h and h > 0 else 0
                op = u.prevout.to_str()
                out.append({
                    'outpoint': op, 'address': u.address, 'value_sat': u.value_sats(),
                    'confirmations': conf,
                    'label': w.get_label_for_outpoint(op) or w.get_label_for_address(u.address),
                    'frozen_coin': bool(w.is_frozen_coin(u)),
                    'frozen_address': bool(w.is_frozen_address(u.address)),
                    'spendable': not (w.is_frozen_coin(u) or w.is_frozen_address(u.address)),
                })
            out.sort(key=lambda c: -c['value_sat'])
            return out
        return await self._run(work)

    async def ios_freeze_coin(self, path: str, outpoint: str, freeze: bool) -> bool:
        def work():
            self._wallet(path).set_frozen_state_of_coins([outpoint], bool(freeze))
            return True
        return await self._run(work)

    async def ios_freeze_address(self, path: str, address: str, freeze: bool) -> bool:
        def work():
            self._wallet(path).set_frozen_state_of_addresses([address], bool(freeze))
            return True
        return await self._run(work)

    async def ios_make_tx(self, path: str, destination: str, amount_sat: Any, fee_rate: str,
                          rbf: bool = True, coins: Optional[list] = None) -> dict:
        """Builds an UNSIGNED tx for preview. amount_sat may be an int or "!" for max."""
        def work():
            w = self._wallet(path)
            if not is_address(destination):
                raise UserFacingException("invalid bitcoin address")
            value = '!' if str(amount_sat) == '!' else int(amount_sat)
            selected = None
            if coins:
                wanted = set(coins)
                selected = [c for c in w.get_utxos() if c.prevout.to_str() in wanted]
                if not selected:
                    raise UserFacingException("none of the selected coins are available")
            else:
                selected = w.get_spendable_coins(None)
            out = PartialTxOutput.from_address_and_value(destination, value)
            tx = w.make_unsigned_transaction(coins=selected, outputs=[out],
                                             fee_policy=self._fee_policy_for_rate(fee_rate), rbf=bool(rbf))
            fee = tx.get_fee()
            vsize = tx.estimated_size()
            return {
                'psbt': base64.b64encode(tx.serialize_as_bytes(force_psbt=True)).decode(),
                'fee_sat': fee, 'vsize': vsize,
                'fee_rate': str(round(Decimal(fee) / max(vsize, 1), 1)) if fee is not None else None,
                'outputs': [{'address': o.address, 'value_sat': o.value, 'is_mine': bool(w.is_mine(o.address)),
                             'is_change': bool(w.is_mine(o.address) and w.is_change(o.address))}
                            for o in tx.outputs()],
                'rbf': tx.is_rbf_enabled(),
                'amount_sat': sum(o.value for o in tx.outputs() if not w.is_mine(o.address)),
            }
        return await self._run(work)

    async def ios_sign_broadcast(self, path: str, tx: str, password: Optional[str] = None,
                                 broadcast: bool = True, label: str = '') -> dict:
        """Signs a PSBT/hex (as produced by ios_make_tx / ios_decode_tx) and optionally broadcasts it."""
        w = self._wallet(path)

        def sign():
            t = tx_from_any(tx)
            if isinstance(t, PartialTransaction):
                t.add_info_from_wallet(w)
                if not t.is_complete():
                    w.sign_transaction(t, self._pw(password))
            if label and t.txid():
                with contextlib.suppress(Exception):
                    w.set_label(t.txid(), label)
            return t
        t = await self._run(sign)
        if not t.is_complete():
            return {'complete': False, 'txid': t.txid(), 'broadcast': False,
                    'psbt': base64.b64encode(t.serialize_as_bytes(force_psbt=True)).decode()}
        if broadcast:
            await self._broadcast_tx(w, t)
        return {'complete': True, 'txid': t.txid(), 'broadcast': bool(broadcast), 'hex': t.serialize()}

    async def ios_decode_tx(self, path: str, raw: str) -> dict:
        """Parse a pasted/scanned raw hex or base64/PSBT transaction for inspection."""
        def work():
            w = self._wallet(path)
            raw_s = raw.strip()
            try:
                t = tx_from_any(raw_s)
            except Exception as e:
                raise UserFacingException(f"could not parse transaction: {e}") from e
            if isinstance(t, PartialTransaction):
                t.add_info_from_wallet(w)
            info = w.get_tx_info(t)
            fee = t.get_fee() if isinstance(t, PartialTransaction) else info.fee
            return {
                'txid': t.txid(), 'complete': t.is_complete(), 'is_psbt': isinstance(t, PartialTransaction),
                'amount_sat': info.amount, 'fee_sat': fee, 'vsize': t.estimated_size(),
                'status': info.status, 'can_sign': (not w.is_watching_only()) and not t.is_complete(),
                'inputs': [{'prevout': i.prevout.to_str(), 'address': w.adb.get_txin_address(i)} for i in t.inputs()],
                'outputs': [{'address': o.address, 'value_sat': o.value, 'is_mine': bool(o.address and w.is_mine(o.address))}
                            for o in t.outputs()],
                'tx': (base64.b64encode(t.serialize_as_bytes(force_psbt=True)).decode()
                       if isinstance(t, PartialTransaction) and not t.is_complete() else t.serialize()),
            }
        return await self._run(work)

    # ------------------------------------------------------------------ receive
    async def ios_create_request(self, path: str, amount_sat: int = 0, memo: str = '', expiry: int = 3600) -> dict:
        def work():
            w = self._wallet(path)
            addr = w.get_unused_address()
            if addr is None:
                addr = w.create_new_address(False)
            key = w.create_request(int(amount_sat) or None, memo or '', int(expiry) or None, addr)
            return w.export_request(w.get_request(key))
        return await self._run(work)

    async def ios_preview_uri(self, path: str, address: str, amount_sat: int = 0, memo: str = '') -> str:
        from electrum.bip21 import create_bip21_uri
        return create_bip21_uri(address, int(amount_sat) or None, memo or None)

    async def ios_unused_address(self, path: str) -> str:
        def work():
            w = self._wallet(path)
            return w.get_unused_address() or w.create_new_address(False)
        return await self._run(work)

    async def ios_list_requests(self, path: str) -> list:
        def work():
            w = self._wallet(path)
            return [w.export_request(r) for r in w.get_sorted_requests() if r.get_address()]
        return await self._run(work)

    async def ios_delete_request(self, path: str, request_id: str) -> bool:
        def work():
            self._wallet(path).delete_request(request_id)
            return True
        return await self._run(work)

    # ------------------------------------------------------------------ addresses
    async def ios_addresses(self, path: str, kind: str = 'receiving', filter: str = 'all') -> list:
        """kind: receiving|change ; filter: all|funded|unused"""
        def work():
            w = self._wallet(path)
            addrs = w.get_receiving_addresses() if kind == 'receiving' else w.get_change_addresses()
            out = []
            for a in addrs:
                c, u, x = w.get_addr_balance(a)
                bal = int(c + u + x)
                used = w.adb.is_used(a)
                if filter == 'funded' and bal <= 0:
                    continue
                if filter == 'unused' and (used or bal > 0):
                    continue
                out.append({'address': a, 'label': w.get_label_for_address(a), 'balance_sat': bal,
                            'used': bool(used), 'frozen': bool(w.is_frozen_address(a)),
                            'tx_count': len(w.adb.get_address_history(a))})
            return out
        return await self._run(work)

    async def ios_private_key(self, path: str, address: str, password: Optional[str] = None) -> str:
        def work():
            w = self._wallet(path)
            if not w.is_mine(address):
                raise UserFacingException("address does not belong to this wallet")
            if not w.can_export():
                raise UserFacingException("this wallet cannot export private keys")
            return w.export_private_key(address, self._pw(password))
        return await self._run(work)

    # ------------------------------------------------------------------ wallet menu
    async def ios_wallet_info(self, path: str) -> dict:
        def work():
            w = self._wallet(path)
            keystores = []
            for ks in w.get_keystores():
                keystores.append({
                    'type': ks.type if hasattr(ks, 'type') else type(ks).__name__,
                    'xpub': ks.get_master_public_key() if hasattr(ks, 'get_master_public_key') else None,
                    'derivation': ks.get_derivation_prefix() if hasattr(ks, 'get_derivation_prefix') else None,
                    'fingerprint': ks.get_root_fingerprint() if hasattr(ks, 'get_root_fingerprint') else None,
                    'has_seed': bool(ks.has_seed()) if hasattr(ks, 'has_seed') else False,
                    'watching_only': bool(ks.is_watching_only()),
                })
            script_type = None
            with contextlib.suppress(Exception):
                script_type = w.get_txin_type(w.get_receiving_addresses()[0])
            ln_id = None
            if w.has_lightning():
                with contextlib.suppress(Exception):
                    ln_id = w.lnworker.node_keypair.pubkey.hex()
            return {
                'name': os.path.basename(w.storage.path) if w.storage else '',
                'path': w.storage.path if w.storage else path,
                'wallet_type': w.wallet_type,
                'script_type': script_type,
                'is_multisig': len(w.get_keystores()) > 1,
                'keystores': keystores,
                'has_seed': bool(w.has_seed()),
                'watching_only': w.is_watching_only(),
                'has_password': bool(w.has_password()),
                'storage_encrypted': bool(w.has_storage_encryption()),
                'has_lightning': w.has_lightning(),
                'lightning_node_id': ln_id,
                'gap_limit': w.gap_limit,
                'num_addresses': len(w.get_addresses()),
                'network': constants.net.NET_NAME,
            }
        return await self._run(work)

    async def ios_change_password(self, path: str, old_password: Optional[str], new_password: Optional[str],
                                  encrypt_file: bool = True) -> bool:
        def work():
            w = self._wallet(path)
            try:
                w.update_password(self._pw(old_password), self._pw(new_password), encrypt_storage=bool(encrypt_file))
            except InvalidPassword as e:
                raise UserFacingException("wrong password") from e
            w.save_db()
            return True
        return await self._run(work)

    async def ios_export_backup(self, path: str) -> str:
        """Copies the (still encrypted) wallet file into <data>/backups and returns the new path so the
        Swift side can hand it to the iOS share sheet."""
        def work():
            w = self._wallet(path)
            w.save_db()
            src = w.storage.path
            bdir = os.path.join(os.path.dirname(self.wallets_dir), 'backups')
            os.makedirs(bdir, mode=0o700, exist_ok=True)
            dst = os.path.join(bdir, f"{os.path.basename(src)}_backup_{time.strftime('%Y%m%d-%H%M%S')}")
            for old in os.listdir(bdir):            # shared copies are transient: keep only the newest
                try:
                    os.remove(os.path.join(bdir, old))
                except OSError:
                    pass
            shutil.copyfile(src, dst)
            os.chmod(dst, 0o600)
            return dst
        return await self._run(work)

    async def ios_export_labels(self, path: str) -> str:
        return await self._run(lambda: json.dumps(self._wallet(path).get_all_labels(), indent=2, sort_keys=True))

    async def ios_import_labels(self, path: str, data: str) -> int:
        def work():
            w = self._wallet(path)
            try:
                labels = json.loads(data)
                assert isinstance(labels, dict)
            except Exception as e:
                raise UserFacingException("labels file must be a JSON object {key: label}") from e
            n = 0
            for k, v in labels.items():
                if isinstance(k, str) and isinstance(v, str) and w.set_label(k, v):
                    n += 1
            w.save_db()
            return n
        return await self._run(work)

    # ------------------------------------------------------------------ messages
    async def ios_sign_message(self, path: str, address: str, message: str, password: Optional[str] = None) -> str:
        def work():
            w = self._wallet(path)
            sig = w.sign_message(address=address, message=message, password=self._pw(password))
            return base64.b64encode(sig).decode('ascii')
        return await self._run(work)

    async def ios_verify_message(self, address: str, signature: str, message: str) -> bool:
        def work():
            from electrum.wallet import Abstract_Wallet
            try:
                return bool(Abstract_Wallet.verify_message(address=address, signature=signature, message=message))
            except Exception:
                return False
        return await self._run(work)

    async def ios_encrypt_message(self, pubkey: str, message: str) -> str:
        def work():
            from electrum.wallet import Abstract_Wallet
            return Abstract_Wallet.encrypt_message(pubkey=pubkey, message=message)
        return await self._run(work)

    async def ios_decrypt_message(self, path: str, pubkey: str, message: str, password: Optional[str] = None) -> str:
        def work():
            w = self._wallet(path)
            pw = self._pw(password)
            if w.has_keystore_encryption() and not pw:
                raise UserFacingException("This wallet is password-protected. Enter the wallet password to decrypt.")
            return w.decrypt_message(pubkey=pubkey, message=message, password=pw).decode('utf-8')
        return await self._run(work)

    async def ios_pubkey_for_address(self, path: str, address: str) -> str:
        def work():
            w = self._wallet(path)
            if not w.is_mine(address):
                raise UserFacingException("address does not belong to this wallet")
            return w.get_public_keys(address)[0]
        return await self._run(work)

    # ------------------------------------------------------------------ network & preferences
    async def ios_network_info(self) -> dict:
        net = self.network
        if not net:
            return {'offline': True}
        params = net.get_parameters()
        iface = net.interface
        peers = []
        for srv in net.get_interfaces():
            peers.append(srv.to_friendly_name())
        known = []
        with contextlib.suppress(Exception):
            for host, d in net.get_servers().items():
                port = d.get('s') or d.get('t')
                if port:
                    known.append(f"{host}:{port}:{'s' if d.get('s') else 't'}")
            known = sorted(known)[:100]
        px = params.proxy
        return {
            'offline': False,
            'connected': net.is_connected(),
            'server': params.server.net_addr_str() if params.server else None,
            'server_display': iface.server.to_friendly_name() if iface else None,
            'auto_connect': bool(params.auto_connect),
            'oneserver': bool(params.oneserver),
            'height': net.get_local_height(),
            'server_height': net.get_server_height(),
            'peers': peers,
            'known_servers': known,
            'proxy': {'enabled': bool(px and px.enabled), 'mode': px.mode if px else 'socks5',
                      'host': px.host if px else '', 'port': px.port if px else ''},
            'chains': len(net.get_blockchains()),
        }

    async def ios_set_network(self, server: Optional[str] = None, auto_connect: Optional[bool] = None,
                              proxy_enabled: Optional[bool] = None, proxy_mode: Optional[str] = None,
                              proxy_host: Optional[str] = None, proxy_port: Optional[str] = None) -> bool:
        from electrum.network import NetworkParameters, ProxySettings
        from electrum.interface import ServerAddr
        net = self.network
        if not net:
            raise UserFacingException("offline mode")
        cur = net.get_parameters()
        srv = cur.server
        if server:
            try:
                srv = ServerAddr.from_str(server.strip())
            except Exception as e:
                raise UserFacingException("server must look like host:port:s (s=SSL, t=TCP)") from e
        px = ProxySettings()
        px.enabled = cur.proxy.enabled if proxy_enabled is None else proxy_enabled
        px.mode = proxy_mode or cur.proxy.mode
        px.host = cur.proxy.host if proxy_host is None else proxy_host
        px.port = cur.proxy.port if proxy_port is None else proxy_port
        px.user, px.password = cur.proxy.user, cur.proxy.password
        if px.enabled and not (px.host and str(px.port).isdigit()):
            raise UserFacingException("proxy needs a host and a numeric port (e.g. 127.0.0.1:9050)")
        await net.set_parameters(NetworkParameters(
            server=srv, proxy=px, auto_connect=cur.auto_connect if auto_connect is None else auto_connect,
            oneserver=cur.oneserver))
        return True

    async def ios_get_preferences(self) -> dict:
        fx = self.daemon.fx
        return {
            'base_unit': self.config.get_base_unit(), 'base_units': list(BASE_UNITS),
            'fx_enabled': bool(fx and fx.is_enabled()),
            'fx_currency': fx.get_currency() if fx else None,
            'fx_exchange': fx.config_exchange() if fx else None,
            'currencies': sorted(fx.get_currencies(False)) if fx else [],
            'exchanges': sorted(fx.get_exchanges_by_ccy(fx.get_currency(), False)) if fx else [],
            'expiry_choices': list(RECEIVE_EXPIRY_CHOICES.keys()),
        }

    async def ios_set_preferences(self, base_unit: Optional[str] = None, fx_enabled: Optional[bool] = None,
                                  fx_currency: Optional[str] = None, fx_exchange: Optional[str] = None) -> bool:
        def work():
            fx = self.daemon.fx
            if base_unit:
                if base_unit not in BASE_UNITS:
                    raise UserFacingException("unknown base unit")
                self.config.set_base_unit(base_unit)
            if fx:
                if fx_currency:
                    fx.set_currency(fx_currency)
                if fx_exchange:
                    fx.set_exchange(fx_exchange)
                if fx_enabled is not None:
                    fx.set_enabled(bool(fx_enabled))
            return True
        return await self._run(work)

    # ------------------------------------------------------------------ lightning
    async def ios_lightning(self, path: str) -> dict:
        def work():
            w = self._wallet(path)
            if not w.has_lightning():
                return {'enabled': False}
            ln = w.lnworker
            chans = []
            for chan in ln.channels.values():
                from electrum.lnutil import LOCAL, REMOTE
                with contextlib.suppress(Exception):
                    chans.append({
                        'channel_point': chan.funding_outpoint.to_str(),
                        'short_id': chan.short_id_for_GUI(),
                        'alias': ln.get_node_alias(chan.node_id) or chan.node_id.hex()[:16],
                        'peer': chan.node_id.hex(),
                        'state': chan.get_state_for_GUI(),
                        'capacity_sat': chan.get_capacity(),
                        'local_balance_sat': int(chan.balance(LOCAL) // 1000),
                        'remote_balance_sat': int(chan.balance(REMOTE) // 1000),
                        'can_send_sat': int(chan.available_to_spend(LOCAL) // 1000),
                        'can_receive_sat': int(chan.available_to_spend(REMOTE) // 1000),
                        'is_backup': chan.is_backup(),
                        'is_active': chan.is_active() if hasattr(chan, 'is_active') else False,
                    })
            return {'enabled': True, 'node_id': ln.node_keypair.pubkey.hex(), 'channels': chans}
        return await self._run(work)

    async def ios_open_channel(self, path: str, connection_string: str, amount_sat: int,
                               password: Optional[str] = None) -> str:
        """Mirrors the `open_channel` daemon command (network I/O stays on the loop)."""
        w = self._wallet(path)
        if not w.can_have_lightning():
            raise UserFacingException("This wallet cannot create new channels")
        peer = await w.lnworker.lnpeermgr.add_peer(connection_string)
        chan, _funding_tx = await w.lnworker.open_channel_with_peer(
            peer, int(amount_sat), push_sat=0, public=False, zeroconf=False, password=self._pw(password))
        return chan.funding_outpoint.to_str()

    async def ios_close_channel(self, path: str, channel_point: str, force: bool = False,
                                password: Optional[str] = None) -> str:
        """Mirrors the `close_channel` daemon command."""
        from electrum.lnutil import channel_id_from_funding_tx
        w = self._wallet(path)
        if not w.has_lightning():
            raise UserFacingException("lightning is not enabled for this wallet")
        txid, index = channel_point.split(':')
        chan_id, _ = channel_id_from_funding_tx(txid, int(index))
        if chan_id not in w.lnworker.channels:
            raise UserFacingException(f"Unknown channel {channel_point}")
        coro = w.lnworker.force_close_channel(chan_id) if force else w.lnworker.close_channel(chan_id)
        return await coro

    # ------------------------------------------------------------------ notification events
    def _register_event_callbacks(self) -> None:
        from electrum import util
        util.register_callback(self._on_wallet_event, ['new_transaction', 'verified'])

    def _push_event(self, **ev) -> None:
        self._event_seq += 1
        ev['seq'] = self._event_seq
        ev['ts'] = int(time.time())
        self._events.append(ev)

    def _on_wallet_event(self, event, *args) -> None:
        """Runs on the daemon's loop thread. Must be cheap and must never raise."""
        try:
            wallet = args[0]
            name = os.path.basename(wallet.storage.path) if getattr(wallet, 'storage', None) else ''
            if event == 'new_transaction':
                tx = args[1]
                delta = wallet.get_wallet_delta(tx)
                if not delta.is_relevant:
                    return
                txid = tx.txid()
                amount = int(delta.delta)
                height = wallet.adb.get_tx_height(txid).height()
                self._push_event(kind='sent' if amount < 0 else 'received', txid=txid, amount_sat=amount,
                                 height=height, wallet=name, synced=bool(wallet.is_up_to_date()))
            elif event == 'verified':
                txid = args[1]
                tx = wallet.db.get_transaction(txid)
                if tx is None:
                    return
                delta = wallet.get_wallet_delta(tx)
                if not delta.is_relevant:
                    return
                self._push_event(kind='confirmed', txid=txid, amount_sat=int(delta.delta),
                                 height=args[2].height(), wallet=name, synced=bool(wallet.is_up_to_date()))
        except Exception:  # noqa: a notification problem must not disturb the wallet
            pass

    async def ios_poll_events(self, since: int = 0) -> dict:
        evs = [e for e in list(self._events) if e['seq'] > int(since)]
        return {'events': evs, 'latest': self._event_seq}

    # ------------------------------------------------------------------ PSBT QR, proxy test, about
    async def ios_tx_qr(self, tx: str) -> dict:
        """Base43 payload (Electrum's QR format) for a PSBT / raw tx, for air-gapped signing."""
        def work():
            t = tx_from_any(tx)
            data, is_complete = t.to_qr_data()
            return {'data': data, 'length': len(data), 'is_complete': is_complete,
                    'fits_in_qr': len(data) <= 2900}
        return await self._run(work)

    async def ios_test_proxy(self, host: str = '127.0.0.1', port: int = 9050) -> dict:
        """Checks that something speaking SOCKS5 answers on host:port (e.g. Orbot's 127.0.0.1:9050)."""
        try:
            reader, writer = await asyncio.wait_for(asyncio.open_connection(host, int(port)), timeout=4)
        except Exception as e:
            return {'ok': False, 'message': f"Cannot connect to {host}:{port} ({type(e).__name__}). Is Orbot running with VPN/SOCKS enabled?"}
        try:
            writer.write(b"\x05\x01\x00")  # SOCKS5, one method: no auth
            await writer.drain()
            resp = await asyncio.wait_for(reader.readexactly(2), timeout=4)
            if resp[0] == 5:
                return {'ok': True, 'message': f"SOCKS5 proxy reachable at {host}:{port}."}
            return {'ok': False, 'message': f"{host}:{port} answered, but it is not a SOCKS5 proxy."}
        except Exception as e:
            return {'ok': False, 'message': f"{host}:{port} is open but did not answer like SOCKS5 ({type(e).__name__})."}
        finally:
            writer.close()

    async def ios_about(self) -> dict:
        def work():
            from electrum import version
            secp = 'ok'
            try:
                ecc.ECPrivkey(bytes([1]) * 32).get_public_key_hex()
            except Exception as e:  # noqa
                secp = f"unavailable ({type(e).__name__})"
            return {
                'electrum_version': version.ELECTRUM_VERSION,
                'protocol': f"{version.PROTOCOL_VERSION_MIN}–{version.PROTOCOL_VERSION_MAX}",
                'python': platform.python_version() + f" ({sys.implementation.name})",
                'libsecp256k1': secp,
                'network': constants.net.NET_NAME,
            }
        return await self._run(work)

    # ------------------------------------------------------------------ restore (BIP39, derivation paths, keys)
    _BIP39_SCRIPTS = ('p2pkh', 'p2wpkh-p2sh', 'p2wpkh')

    def _default_derivations(self) -> dict:
        from electrum import keystore
        return {
            'p2pkh': keystore.bip44_derivation(0, bip43_purpose=44),         # Legacy,        BIP44
            'p2wpkh-p2sh': keystore.bip44_derivation(0, bip43_purpose=49),   # P2SH-SegWit,   BIP49
            'p2wpkh': keystore.bip44_derivation(0, bip43_purpose=84),        # Native SegWit, BIP84
        }

    async def ios_restore_inspect(self, text: str, bip39: bool = False) -> dict:
        """Classifies what was typed into the restore screen with the same checks the desktop wizard uses:
        address list, WIF keys, xpub/xprv (any SLIP-0132 prefix), Electrum seed or BIP39 seed."""
        def work():
            from electrum import keystore, mnemonic
            from electrum.bip32 import xpub_type
            t = (text or '').strip()
            out = {'kind': 'empty', 'message': '', 'ok': False, 'suggest_bip39': False,
                   'can_passphrase': False, 'derivations': self._default_derivations()}
            if not t:
                return out
            if keystore.is_address_list(t):
                n = len(t.split())
                out.update(kind='addresses', ok=True, message=f"{n} address{'es' if n != 1 else ''} (watch-only)")
                return out
            if keystore.is_private_key_list(t):
                n = len(keystore.get_private_keys(t))
                out.update(kind='privkeys', ok=True, message=f"{n} private key{'s' if n != 1 else ''} (WIF)")
                return out
            if keystore.is_master_key(t):
                try:
                    k = keystore.from_master_key(t)
                except Exception as e:
                    out.update(kind='invalid', message=f"Invalid extended key: {e}")
                    return out
                kinds = {'standard': 'Legacy (P2PKH)', 'p2wpkh': 'Native SegWit (P2WPKH)',
                         'p2wpkh-p2sh': 'P2SH-SegWit (P2WPKH-P2SH)'}
                if isinstance(k, keystore.Xpub):
                    xt = xpub_type(k.xpub)
                    if xt not in kinds:
                        out.update(kind='unsupported',
                                   message=f"Wrong key type ({xt}): multisig keys can't make a single-signature wallet")
                        return out
                    what = 'private key (spendable)' if not k.is_watching_only() else 'public key (watch-only)'
                    out.update(kind='masterkey', ok=True, message=f"Extended {what}, {kinds[xt]}")
                else:
                    out.update(kind='masterkey', ok=True, message="Old-style Electrum master key")
                return out
            if not bip39:
                seed_type = mnemonic.calc_seed_type(t)
                if seed_type:
                    if mnemonic.is_any_2fa_seed_type(seed_type):
                        out.update(kind='unsupported', message="2FA (TrustedCoin) seeds are not supported in this app")
                        return out
                    out.update(kind='electrum_seed', ok=True, can_passphrase=mnemonic.can_seed_have_passphrase(t),
                               message=f"Electrum seed ({seed_type})")
                    return out
            is_checksum, is_wordlist = keystore.bip39_is_checksum_valid(t)
            if is_wordlist:
                out.update(kind='bip39', ok=True, suggest_bip39=not bip39, can_passphrase=True,
                           message="BIP39 seed" if is_checksum else "BIP39 seed: checksum failed (it can still be restored)")
            else:
                out.update(kind='invalid',
                           message="Unknown BIP39 wordlist" if bip39 else "Not a valid seed, extended key, WIF key or address list")
            return out
        return await self._run(work)

    async def ios_restore_preview(self, text: str, script_type: str, derivation_path: str,
                                  passphrase: Optional[str] = None) -> dict:
        """First receiving address of a BIP39 seed for the chosen script type and derivation path, so the user
        can compare it with the old wallet before restoring."""
        def work():
            from electrum import keystore, bitcoin
            from electrum.bip32 import normalize_bip32_derivation
            if script_type not in self._BIP39_SCRIPTS:
                raise UserFacingException("Unsupported script type")
            try:
                deriv = normalize_bip32_derivation(derivation_path)
            except Exception:
                raise UserFacingException("Invalid derivation path")
            if not deriv:
                raise UserFacingException("Invalid derivation path")
            root_seed = keystore.bip39_to_seed(' '.join((text or '').split()), passphrase=passphrase or '')
            xtype = 'standard' if script_type == 'p2pkh' else script_type
            k = keystore.from_bip43_rootseed(root_seed, derivation=deriv, xtype=xtype)
            pubkey = k.derive_pubkey(0, 0)
            return {'address': bitcoin.pubkey_to_address(script_type, pubkey.hex()), 'derivation': deriv}
        return await self._run(work)

    async def ios_restore_bip39(self, wallet_path: str, text: str, password: str, script_type: str,
                                derivation_path: str, passphrase: Optional[str] = None) -> str:
        """Creates a wallet file from a BIP39 seed with an explicit script type and derivation path. It uses the
        same NewWalletWizard.create_storage() as the desktop and Android wizards; the app then opens the file
        with the normal load_wallet call."""
        def work():
            from electrum.bip32 import normalize_bip32_derivation
            from electrum.wizard import NewWalletWizard
            real = os.path.realpath(wallet_path)
            root = os.path.realpath(self.wallets_dir)
            if real == root or os.path.commonpath([real, root]) != root:
                raise UserFacingException("The wallet file must be inside the app's wallets folder")
            if script_type not in self._BIP39_SCRIPTS:
                raise UserFacingException("Unsupported script type")
            if not password:
                raise UserFacingException("A wallet password is required")
            try:
                deriv = normalize_bip32_derivation(derivation_path)
            except Exception:
                raise UserFacingException("Invalid derivation path")
            seed = ' '.join((text or '').split())
            if not deriv or not seed:
                raise UserFacingException("Enter a seed phrase and a derivation path")

            class _StorageWriter(NewWalletWizard):
                def __init__(self):  # create_storage() needs neither plugins nor a daemon here
                    pass

            data = {
                'wallet_type': 'standard', 'keystore_type': 'haveseed', 'seed_type': 'bip39', 'seed': seed,
                'seed_extend': bool(passphrase), 'seed_extra_words': passphrase or '',
                'script_type': script_type, 'derivation_path': deriv,
                'password': password, 'encrypt': True,
            }
            _StorageWriter().create_storage(real, data)
            return real
        return await self._run(work)

    # ------------------------------------------------------------------ console
    async def ios_console_arm(self, enable: bool = True, seconds: int = 600) -> bool:
        """The console can run arbitrary Python inside the wallet process, so it stays locked until the UI
        has authenticated the user (Face ID / passcode) and arms it for a short time. Never persisted."""
        self._console_armed_until = (time.monotonic() + max(1, min(int(seconds), 1800))) if enable else 0.0
        return bool(enable)

    async def ios_console(self, path: str, code: str) -> dict:
        """Evaluates a Python snippet with `wallet`, `network`, `daemon`, `config`, `commands` in scope
        (mirrors the Qt Console tab). Runs on the wallet worker thread; stdout/stderr are captured."""
        if time.monotonic() >= self._console_armed_until:
            raise UserFacingException("The console is locked. Leave and re-open it to unlock with Face ID / passcode.")
        def work():
            from electrum import commands as _commands
            w = self.daemon.get_wallet(path)
            ns = self._console_ns.setdefault(path, {'__name__': '__ios_console__'})
            ns.update(wallet=w, network=self.network, daemon=self.daemon, config=self.config,
                      commands=_commands, bitcoin=bitcoin, ecc=ecc, bfh=bfh)
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
                try:
                    try:
                        res = eval(compile(code, '<console>', 'eval'), ns)
                        if res is not None:
                            print(repr(res))
                    except SyntaxError:
                        exec(compile(code, '<console>', 'exec'), ns)
                except BaseException:  # noqa: console must never crash the bridge
                    traceback.print_exc(limit=3)
            return {'output': buf.getvalue()[-20000:]}
        return await self._run(work)


def _readable_errors(fn):
    """The daemon turns any non-UserFacingException into the useless text "internal error while executing
    RPC". Re-raise it with the exception type and message so the UI can show what actually failed (the
    message goes only to the local app UI; it never contains secrets, which are not part of exceptions)."""
    params = inspect.signature(fn).parameters
    takes_path = 'path' in params or any(p.kind is p.VAR_KEYWORD for p in params.values())

    @functools.wraps(fn)
    async def inner(*args, **kwargs):
        # The Swift side adds the open wallet's `path` to every call; methods that are not wallet-specific
        # (about, encrypt, verify, network, ...) simply don't take it.
        if not takes_path:
            kwargs.pop('path', None)
        try:
            return await fn(*args, **kwargs)
        except (UserFacingException, asyncio.CancelledError):
            raise
        except Exception as e:
            raise UserFacingException(f"{type(e).__name__}: {e}") from e
    return inner


def register_all(commands_server, bridge: IOSBridge) -> None:
    """Registers every public `ios_*` coroutine of `bridge` on the daemon's JSON-RPC server."""
    for name in dir(bridge):
        if name.startswith('ios_'):
            commands_server.register_method(name, _readable_errors(getattr(bridge, name)))
