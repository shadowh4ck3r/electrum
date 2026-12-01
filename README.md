# Electrum for iOS

**iOS Edition by Toolsbrain**

A native iOS port of the [Electrum Bitcoin Wallet](https://electrum.org) combining Electrum's full Python 3.13 cryptographic core with a native SwiftUI interface for iPhone.

> **Independent Edition:** Developed and maintained for iOS by **Toolsbrain**. This project is built on top of Electrum's open-source codebase and is not affiliated with or endorsed by Electrum Technologies GmbH.

---

## Features

- **Full Electrum Core on iOS:** Powered by Python 3.13 for iOS (`iphoneos-arm64`), native `libsecp256k1`, and `cryptography`.
- **Wallet Management:** Create new wallets, restore from seed phrase, or import existing extensionless desktop Electrum wallet files directly from the iOS Files app.
- **Send & Receive Bitcoin:**
  - Native `bc1q` (SegWit) address generation and BIP-21 QR codes with custom amounts, descriptions, and expiry timers.
  - Built-in camera QR code scanner (`AVFoundation`) for scanning `bitcoin:` URIs and addresses.
- **Advanced Fee & UTXO Controls:**
  - **Replace-By-Fee (RBF):** Bump fees on unconfirmed outgoing transactions.
  - **Child-Pays-For-Parent (CPFP):** Accelerate unconfirmed incoming transactions.
  - **Coin Control & Addresses:** Inspect UTXOs, freeze/unfreeze coins or addresses, and view receiving/change address lists.
- **Network & Tools:**
  - Live ElectrumX server connection status, block height, custom server/proxy configuration, message signing/verification, raw transaction/PSBT loader, and interactive Python console.

---

## Installation (Sideloading `.ipa`)

Download the latest `.ipa` from the **Releases** tab and install it on your iPhone using your preferred sideloading tool:

- **TrollStore** (Permanent installation on supported iOS versions)
- **SideStore / AltStore** (Free Apple ID or Paid Developer Account)
- **Sideloadly / Xcode**

> **Security Tip:** Always verify your seed phrase backup offline before transferring funds.

---

## Building from Source (CI / Cloud Build)

This repository includes an automated macOS cloud build pipeline (`.github/workflows/`) that:
1. Cross-compiles `libsecp256k1` (with `--enable-module-recovery`) and native iOS `arm64` Python wheels.
2. Packages the Python 3.13 runtime, Electrum core, and `ios_bridge` into the iOS app bundle.
3. Compiles and signs the SwiftUI Xcode target into an installable `.ipa`.

---

## License & Attribution

- **Upstream Electrum Core:** Copyright (c) 2011–2026 Thomas Voegtlin and Electrum Contributors. Licensed under the [MIT License](LICENCE).
- **iOS Port & UI/UX:** Copyright (c) 2026 **Toolsbrain**. Licensed under the MIT License.

This software is provided "as is", without warranty of any kind, express or implied.
