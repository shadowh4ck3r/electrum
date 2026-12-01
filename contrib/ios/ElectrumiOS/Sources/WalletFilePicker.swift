import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Native document picker for wallet files (works inside sheets, accepts extensionless files).
/// `asCopy: true` makes iOS copy the chosen file into this app's tmp folder first.
@MainActor
enum WalletFilePicker {
    private static var active: Coordinator?

    static func present(onPick: @escaping (Result<URL, Error>) -> Void) {
        guard let host = topViewController() else {
            onPick(.failure(RPCError(message: "Couldn't open the file picker (no active screen).")))
            return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data, .content], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        let coordinator = Coordinator(onPick: onPick)
        picker.delegate = coordinator
        active = coordinator
        host.present(picker, animated: true)
    }

    static func discardTemporaryCopy(_ url: URL) {
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard url.resolvingSymlinksInPath().path.hasPrefix(tmp) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    @MainActor
    private final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (Result<URL, Error>) -> Void
        init(onPick: @escaping (Result<URL, Error>) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            WalletFilePicker.active = nil
            if let url = urls.first { onPick(.success(url)) }
            else { onPick(.failure(RPCError(message: "No file was selected."))) }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            WalletFilePicker.active = nil
        }
    }
}

// MARK: - wallet-file helpers used by the picker flow

extension AppModel {
    /// Copies a picked wallet file into the wallets folder, keeping its name
    /// (`name-imported`, `name-imported-2`, ... if the name is already taken).
    func importPickedWallet(_ url: URL) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: walletsDir, withIntermediateDirectories: true)
        let picked = url.lastPathComponent
        let base = (picked.isEmpty || picked.hasPrefix(".")) ? "wallet" : picked
        var dest = walletsDir.appendingPathComponent(base)
        var n = 1
        while fm.fileExists(atPath: dest.path) {
            n += 1
            dest = walletsDir.appendingPathComponent(n == 2 ? "\(base)-imported" : "\(base)-imported-\(n - 1)")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try fm.copyItem(at: url, to: dest)
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                              ofItemAtPath: dest.path)
        return dest.path
    }

    /// Same as `inspectWallet`, but rejects hardware-device-encrypted files with a clear message.
    func inspectWalletChecked(path: String) async throws -> Bool {
        let r = try await rpc.call("ios_inspect_wallet", ["path": path]) as? [String: Any]
        if (r?["encrypted_with_hw_device"] as? Bool) == true {
            throw RPCError(message: "This wallet file is encrypted with a hardware device, which this app can't unlock.")
        }
        return (r?["encrypted"] as? Bool) ?? false
    }

    /// Removes a just-imported file that turned out not to be a usable wallet.
    func discardImportedWallet(_ path: String) {
        guard path.hasPrefix(walletsDir.path), path != walletPath else { return }
        try? FileManager.default.removeItem(atPath: path)
    }
}
