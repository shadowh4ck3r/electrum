import SwiftUI
import LocalAuthentication
import Security

// MARK: - Keychain (tiny wrapper; the app-lock flag lives here so it cannot be flipped by editing UserDefaults)
enum Keychain {
    private static let service = "org.electrum.ios.security"
    static func set(_ key: String, _ value: Bool) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data([value ? 1 : 0])
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
    static func bool(_ key: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, let b = d.first else { return false }
        return b == 1
    }
}

enum AutoLock: String, CaseIterable, Identifiable {
    case immediately = "Immediately", oneMinute = "1 minute", fiveMinutes = "5 minutes", never = "Never"
    var id: String { rawValue }
    var seconds: TimeInterval? {
        switch self { case .immediately: return 0; case .oneMinute: return 60; case .fiveMinutes: return 300; case .never: return nil }
    }
}

/// Face ID / Touch ID app lock, per-action biometric checks and the app-switcher mask.
@MainActor
final class SecurityManager: ObservableObject {
    private let d = UserDefaults.standard

    @Published var lockEnabled: Bool { didSet { Keychain.set("lock_enabled", lockEnabled) } }
    @Published var autoLock: AutoLock { didSet { d.set(autoLock.rawValue, forKey: "sec_autolock") } }
    @Published var requireForBroadcast: Bool { didSet { d.set(requireForBroadcast, forKey: "sec_req_broadcast") } }
    @Published var requireForSeed: Bool { didSet { d.set(requireForSeed, forKey: "sec_req_seed") } }
    @Published var requireForKeys: Bool { didSet { d.set(requireForKeys, forKey: "sec_req_keys") } }
    @Published private(set) var locked: Bool
    @Published private(set) var obscured = false
    private var backgroundedAt: Date?
    private var authInProgress = false

    init() {
        let on = Keychain.bool("lock_enabled")
        lockEnabled = on
        locked = on                                   // cold start: locked until authenticated
        autoLock = AutoLock(rawValue: UserDefaults.standard.string(forKey: "sec_autolock") ?? "") ?? .oneMinute
        requireForBroadcast = UserDefaults.standard.bool(forKey: "sec_req_broadcast")
        requireForSeed = UserDefaults.standard.object(forKey: "sec_req_seed") as? Bool ?? true
        requireForKeys = UserDefaults.standard.object(forKey: "sec_req_keys") as? Bool ?? true
    }

    var biometryName: String {
        let c = LAContext(); _ = c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch c.biometryType { case .faceID: return "Face ID"; case .touchID: return "Touch ID"; default: return "Passcode" }
    }
    var canAuthenticate: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    /// Biometrics with device-passcode fallback.
    func authenticate(_ reason: String) async -> Bool {
        let ctx = LAContext()
        ctx.localizedCancelTitle = "Cancel"
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return false }
        authInProgress = true; defer { authInProgress = false }
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    /// Gate for sensitive actions. Allowed when the option is off, or the user authenticates.
    /// If the device has no passcode/biometrics at all, nothing can be asked, so the action is allowed.
    func guardAction(required: Bool, reason: String) async -> Bool {
        guard required, canAuthenticate else { return true }
        return await authenticate(reason)
    }

    func enableLock() async -> Bool {
        guard await authenticate("Enable app lock") else { return false }
        lockEnabled = true; return true
    }

    func unlock() async {
        guard locked else { return }
        if await authenticate("Unlock Electrum") { locked = false }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            obscured = false
            if lockEnabled, !locked, let t = backgroundedAt, let limit = autoLock.seconds, Date().timeIntervalSince(t) >= limit { locked = true }
            backgroundedAt = nil
            if locked { Task { await unlock() } }
        case .inactive:
            obscured = true                     // hides content in the App Switcher snapshot
        case .background:
            obscured = true
            if backgroundedAt == nil { backgroundedAt = Date() }
            if lockEnabled, autoLock == .immediately { locked = true }
        @unknown default: obscured = true
        }
    }
}

/// Covers the whole app while locked or while the scene is not active.
struct PrivacyShield: View {
    @EnvironmentObject var security: SecurityManager
    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            Color(UIColor.systemBackground).opacity(0.92).ignoresSafeArea()
            VStack(spacing: 14) {
                Image("Logo").resizable().frame(width: 84, height: 84).clipShape(RoundedRectangle(cornerRadius: 19))
                Text("Electrum").font(.title2.bold())
                if security.locked && !security.obscured {
                    Button { Task { await security.unlock() } } label: {
                        Label("Unlock with \(security.biometryName)", systemImage: "faceid").padding(.horizontal, 8)
                    }.buttonStyle(.borderedProminent)
                }
            }
        }.transition(.opacity)
    }
}
