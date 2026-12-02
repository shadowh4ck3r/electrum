# Electrum for iOS (native SwiftUI + embedded Python core)

Architecture: SwiftUI app -> embedded CPython (BeeWare Python-Apple-support) ->
unmodified Electrum daemon (`electrum/gui/ios_bridge/server.py`) -> loopback
JSON-RPC (127.0.0.1, random port + random password per launch).

## Official builds and verification
Only `.ipa` files from this repository's Releases page are official. Every CI build prints the IPA's SHA-256
in the run summary, uploads it as `Electrum-unsigned.ipa.sha256`, and (for public repositories) signs a build
provenance attestation. To verify a download: `shasum -a 256 Electrum-unsigned.ipa` must match the release notes,
and `gh attestation verify Electrum-unsigned.ipa --repo shadowh4ck3r/electrum` must succeed.

### Known limitation: `cryptography` on iOS
The iOS build of `cryptography` comes from BeeWare's package index. The only version published there
identifies itself as `47.0.0.dev1`, a development snapshot, because no stable iOS release exists yet. The build
pins it exactly (`cryptography==47.0.0`) and never modifies it. Every CI build records the SHA-256 of its native
extension in the run summary; commit `contrib/ios/crypto-lock.txt` containing `rust_sha256=<that hash>` and
future builds fail if the binary ever changes. Switch to a stable release as soon as one is published.

Wallet files: "Open wallet file…" uses the iOS document picker, copies the file
into the app sandbox (`Application Support/electrum/wallets`), asks the core
whether it is encrypted, then calls `load_wallet`. Same file format as desktop/Android.

## Status
Builds and syncs on CI-built devices (see the root README for the feature list of the Toolsbrain edition).

Implemented: wallet files (+password, extension-less desktop files), create / restore / watch-only,
history + transaction details, send (QR scan, fee presets, RBF, coin control), receive requests,
RBF bump / CPFP / cancel, coins, addresses, labels, network + Orbot proxy, preferences, Lightning view,
message sign/verify/encrypt/decrypt, PSBT / raw tx tools, console, app lock, privacy mode, notifications.
Not yet: multisig co-signer flows, hardware wallets, plugins, localisation.

## Known risks (check these first when CI fails)
1. Native deps: `electrum_ecc` needs libsecp256k1 for iOS (`build_libsecp256k1.sh`)
   and must find the dylib packaged as a framework; `cryptography`/`aiohttp` need
   BeeWare iOS wheels. Check how `electrum_ecc` locates the library.
2. `SUPPORT_TAG` and the `utils.sh`/`install_python` helper name depend on the
   Python-Apple-support release; verify against its README.
3. Python version dir (`python3.13`) in `AppModel.start()` must match PY_VER.
4. Export compliance: Electrum uses cryptography; set the right answers in App Store Connect.
5. Background execution: iOS suspends the app, so the network connection drops and resyncs on resume.

## Local build
    cd contrib/ios && bash scripts/build_support.sh && bash scripts/build_libsecp256k1.sh
    xcodegen generate && open Electrum.xcodeproj
