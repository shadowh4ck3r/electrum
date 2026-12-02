<p align="center">
  <img src="contrib/ios/ElectrumiOS/Assets.xcassets/Logo.imageset/logo.png" width="128" alt="Electrum for iOS icon">
</p>

<h1 align="center">Electrum for iOS</h1>
<p align="center"><b>iOS Edition by Toolsbrain</b></p>

> [!WARNING]
> **Install official builds only.** The only official downloads of this app are the `.ipa` files on this
> repository's [Releases page](https://github.com/shadowh4ck3r/electrum/releases).
> This is open-source code, so anyone can copy it, add code that steals bitcoin, and share it under the same
> name and icon. **Do not install builds from other websites, chats, channels or forks, even if they look identical.**
> Your seed phrase is the only way to recover your coins. Keep it offline, and never type it into anything
> except the wallet restore screen. Nobody from this project will ever ask you for it.
>
> **Verify a download before installing it:**
> 1. Compare its SHA-256 with the one in the release notes: `shasum -a 256 Electrum-unsigned.ipa`
> 2. Check the signed build proof from GitHub (needs the [GitHub CLI](https://cli.github.com)):
>    `gh attestation verify Electrum-unsigned.ipa --repo shadowh4ck3r/electrum`
>
> This is an independent edition by Toolsbrain and is not affiliated with or endorsed by Electrum Technologies GmbH.

<p align="center">
  A native SwiftUI Bitcoin wallet for iPhone, powered by the unmodified open-source
  <a href="https://electrum.org">Electrum</a> core running in an embedded Python runtime.
</p>

> **Independent edition.** iOS port and UI/UX by **Toolsbrain**. Powered by the open-source Electrum Bitcoin
> Wallet core (© Electrum Technologies GmbH and contributors). This project is **not affiliated with or
> endorsed by Electrum Technologies GmbH.**

Repository: <https://github.com/shadowh4ck3r/electrum>

---

## ⚠️ Read this first: back up your seed

* **Write your seed phrase on paper** and keep it offline. Never store it in a screenshot, cloud note or password manager sync you do not control.
* This app is **sideloaded**. If you **delete the app**, or **let the signing certificate expire and then remove/reinstall the app**, iOS can **erase the app sandbox, including your wallet files**. The seed phrase (or an exported wallet backup *plus* its password) is the only reliable way to get your coins back.
* Free Apple ID certificates last **7 days**; paid developer accounts last 1 year. Re-sign *before* expiry (SideStore/AltStore can do this automatically). Re-signing/refreshing an installed app keeps its data; **deleting it does not**.
* Use **More → Export backup** to save an encrypted copy of the wallet file off the phone. It is still protected by your wallet password.

---

## Features

### Wallet & interface
* Dark / Light / **System** appearance (Settings → Appearance), applied app-wide.
* Status header: wallet name, network indicator (green = synced, blue = syncing, red = offline), server, block height, balance in BTC / mBTC / bits / sat and fiat.
* Tabs: **History · Send · Receive · Addresses · More**. *More* hosts every desktop-style tool.
* Official Electrum app icon (full `AppIcon.appiconset`, 1024 px marketing icon included).
* Open desktop wallet files (including **extension-less** files such as `default_wallet`) from the Files app; files are copied into the app sandbox, you are asked for the password if encrypted.
* Wallet menu: wallet information (xpub, script type, derivation path, fingerprint), change password, show seed, export backup, labels import/export (JSON), switch / create / restore wallets.
* Create, restore (seed / xprv / WIF), and **watch-only** wallets from `xpub` / `ypub` / `zpub` (QR scan supported).

### Sending, receiving, history
* Send with **QR scanner** (BIP-21 `bitcoin:` URIs and raw addresses), amount in your base unit or fiat, **Max**, description.
* **Fee presets** from live server estimates: *Next block / Fast*, *~30 mins / Medium*, *Economy*, *Custom sat/vB*, with an estimated fee in sat and fiat.
* **RBF** toggle (on by default) and **coin control** (pick exact UTXOs).
* Receive with description, requested amount (base unit ⇄ fiat), expiry (10 min / 1 hour / 1 day / 1 week / never); the BIP-21 QR updates live; payment requests are saved.
* Tap any transaction for details: amount, status card with neighbouring blocks, fee and fee-rate, TXID (copy / block explorer), note, inputs, outputs, raw hex.
* **Bump fee (RBF)**, **Child-pays-for-parent (CPFP)** and **Cancel (double-spend)** for eligible unconfirmed transactions.
* Coins view with freeze/unfreeze and "spend selected". Addresses view: receiving/change, all/funded/unused, labels, balances, freeze, private key export.

### Security & privacy
* **Face ID / Touch ID app lock** (passcode fallback) with auto-lock: immediately, 1 minute, 5 minutes, never.
* Optional biometric confirmation before **broadcasting**, **viewing the seed**, and **exporting private keys**.
* **App Switcher mask:** the screen is covered whenever the app is not active.
* **Privacy mode:** tap the balance (or the eye icon) to mask every amount as `••••••`.
* QR codes always render black-on-white with a quiet zone, also in Dark Mode, so cameras scan reliably.
* Wallet files are encrypted with your password (Electrum's standard file encryption); the password is never stored.

### Notifications
* Local alerts for incoming payments, broadcast outgoing transactions, and confirmations (driven by Electrum's `new_transaction` / `verified` events). Notified TXIDs and statuses are persisted, so you never get duplicates after a restart.
* Settings → Notifications: enable alerts, **hide amounts on lock screen**, **send test notification**.
* Background refresh (`BGAppRefreshTask`, identifier `org.electrum.ios.refresh`). **Honest limits:** iOS decides when (and whether) to wake the app, and an encrypted wallet can only sync in the background if you unlocked it earlier in the *same* app session (the password is never saved). Do not rely on this for time-critical alerts.

### Network & privacy
* View server, height, peers; auto-connect or a custom `host:port:s` server.
* **Route via Orbot / SOCKS5** one-tap preset (`127.0.0.1:9050`) with a **connection test**; custom proxy supported.

### Air-gapped / hardware-wallet flow
* Watch-only wallet builds an unsigned **PSBT**; show it as a base43 QR (Electrum format), or copy/share base64.
* Scan or paste a signed PSBT / raw transaction under **More → Load transaction**, inspect it, then broadcast. Very large PSBTs do not fit in a single QR; use copy/share for those.

### Tools
Sign / verify message, encrypt / decrypt message, load transaction / PSBT, Lightning channels (node id, channels, balances, open/close), and an interactive Python **console** (`wallet`, `network`, `daemon`, `config`, `commands`).

---

## Architecture

```
SwiftUI app  ──►  embedded CPython (BeeWare Python-Apple-support)
                      └─►  Electrum daemon (electrum/gui/ios_bridge/server.py)
                              └─►  loopback JSON-RPC, 127.0.0.1, random port + password per launch
```

* The Electrum core is **not modified**. `electrum/gui/ios_bridge/methods.py` adds `ios_*` RPCs.
* All wallet work runs on a **dedicated single worker thread** inside Python (serialised, off the asyncio network loop). Swift only uses async `URLSession` calls, so the SwiftUI main thread never blocks.
* Everything lives in the **single app target**: no extensions, so no extra provisioning profiles are needed.

## Building (cloud build)

No Mac is required. `.github/workflows/ios-build.yml` runs on a GitHub macOS runner for every push to the `ios` branch (or manually via *Actions → iOS build → Run workflow*):

1. builds the Python support package and the native libraries (libsecp256k1),
2. generates the Xcode project with XcodeGen (`contrib/ios/project.yml`),
3. builds an **unsigned** device `.app`, verifies architecture / frameworks, and
4. uploads **`Electrum-unsigned.ipa`** as a workflow artifact.

Download the artifact (a zip that contains the `.ipa`) from the finished run.
Local build on a Mac: see [`contrib/ios/README.md`](contrib/ios/README.md).

## Installing the `.ipa` (sideloading)

| Tool | Notes |
|------|-------|
| **TrollStore** | Permanent install on supported iOS versions; no 7-day expiry. Open the `.ipa` with TrollStore. |
| **SideStore** | On-device refresh (needs its VPN/pairing setup). Refreshes certificates in the background. |
| **AltStore** | Needs AltServer on a computer on the same Wi-Fi to refresh every 7 days (free account). |
| **Sideloadly** | Drag the `.ipa` onto Sideloadly with the phone connected; re-install/refresh before expiry. |

Always **refresh/re-sign**, never delete, when a certificate is about to expire (see the warning at the top). Grant Camera, Notification and Face ID permissions when prompted.

## Known limitations

* No hardware-wallet USB/Bluetooth support (use the PSBT QR flow instead).
* No multisig co-signer setup UI yet; existing multisig wallet files can be opened.
* iOS suspends the app in the background, so the server connection drops and resyncs on resume.
* This edition was developed without access to a Mac: expect to fix compile issues on the first CI run.

## License

MIT. See [`LICENCE`](LICENCE).

```
Copyright (c) 2011-2024 The Electrum developers
Copyright (c) 2011-2024 Thomas Voegtlin
Copyright (c) 2025-2026 Toolsbrain (iOS port, SwiftUI front end and ios_bridge)
```

Electrum is © Electrum Technologies GmbH and contributors. See <https://electrum.org>. The iOS edition
(SwiftUI front end, `ios_bridge`, build tooling) is © Toolsbrain, released under the same MIT license.
Neither the Electrum name nor logo implies endorsement of this independent edition.
