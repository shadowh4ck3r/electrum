import Foundation

/// A parsed payment destination: raw address or BIP-21 `bitcoin:` URI.
struct PaymentURI: Equatable {
    var address: String
    var amountBTC: String?     // decimal string in BTC, exactly as in the URI
    var label: String?
    var message: String?

    /// Parses `bitcoin:<addr>?amount=..&label=..&message=..`, an upper-case bech32 QR payload,
    /// or a plain address. Returns nil if nothing address-like was found.
    static func parse(_ raw: String) -> PaymentURI? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        if lower.hasPrefix("bitcoin:") {
            s = String(s.dropFirst("bitcoin:".count))
            if s.hasPrefix("//") { s = String(s.dropFirst(2)) }
            var addr = s
            var query = ""
            if let q = s.firstIndex(of: "?") {
                addr = String(s[s.startIndex..<q])
                query = String(s[s.index(after: q)...])
            }
            var uri = PaymentURI(address: normalize(addr))
            for pair in query.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard kv.count == 2 else { continue }
                let key = String(kv[0]).lowercased()
                let val = String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1])
                switch key {
                case "amount": uri.amountBTC = val
                case "label": uri.label = val
                case "message": uri.message = val
                default: break
                }
            }
            // BIP-21 allows an empty address when a bolt11/other fallback is present; we need an on-chain one.
            return uri.address.isEmpty ? nil : uri
        }
        let a = normalize(s)
        return looksLikeAddress(a) ? PaymentURI(address: a) : nil
    }

    private static func normalize(_ a: String) -> String {
        let t = a.trimmingCharacters(in: .whitespaces)
        // QR codes often upper-case bech32 for the alphanumeric mode
        if t.uppercased() == t, t.uppercased().hasPrefix("BC1") || t.uppercased().hasPrefix("TB1") { return t.lowercased() }
        return t
    }

    static func looksLikeAddress(_ a: String) -> Bool {
        let l = a.lowercased()
        if l.hasPrefix("bc1") || l.hasPrefix("tb1") || l.hasPrefix("bcrt1") { return a.count >= 14 && a.count <= 90 }
        guard let f = a.first, "123mn2".contains(f) else { return false }
        return a.count >= 26 && a.count <= 35
    }

    /// Builds a BIP-21 URI for a receive request (amount in BTC as a plain decimal string).
    static func build(address: String, amountSat: Int?, message: String?) -> String {
        var items: [String] = []
        if let a = amountSat, a > 0 {
            var d = Fmt.amount(a, unit: "BTC").replacingOccurrences(of: ",", with: "")
            while d.hasSuffix("0") { d.removeLast() }
            if d.hasSuffix(".") { d.removeLast() }
            items.append("amount=\(d)")
        }
        if let m = message, !m.isEmpty,
           let enc = m.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            items.append("message=\(enc)")
        }
        return "bitcoin:" + address + (items.isEmpty ? "" : "?" + items.joined(separator: "&"))
    }
}
