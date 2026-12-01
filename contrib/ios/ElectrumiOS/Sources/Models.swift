import Foundation

// MARK: - JSON helpers (the bridge returns plain JSON dictionaries)

extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String? { self[k] as? String }
    func int(_ k: String) -> Int? { (self[k] as? NSNumber)?.intValue }
    func bool(_ k: String) -> Bool { (self[k] as? NSNumber)?.boolValue ?? false }
    func dict(_ k: String) -> [String: Any]? { self[k] as? [String: Any] }
    func arr(_ k: String) -> [[String: Any]] { (self[k] as? [[String: Any]]) ?? [] }
}

// MARK: - Wallet status / header

struct WalletStatus {
    var walletName = ""
    var connected = false
    var connecting = false
    var synced = false
    var server = ""
    var height = 0
    var serverHeight = 0
    var confirmed = 0
    var unconfirmed = 0
    var unmatured = 0
    var fiatEnabled = false
    var fiatCcy = ""
    var fiatRate: Double?
    var baseUnit = "BTC"
    var watchingOnly = false
    var hasLightning = false
    var testnet = false

    init() {}
    init(_ d: [String: Any]) {
        walletName = d.str("wallet_name") ?? ""
        connected = d.bool("connected")
        connecting = d.bool("connecting")
        synced = d.bool("synced")
        server = d.str("server") ?? ""
        height = d.int("height") ?? 0
        serverHeight = d.int("server_height") ?? 0
        confirmed = d.int("confirmed_sat") ?? 0
        unconfirmed = d.int("unconfirmed_sat") ?? 0
        unmatured = d.int("unmatured_sat") ?? 0
        fiatEnabled = d.bool("fiat_enabled")
        fiatCcy = d.str("fiat_ccy") ?? ""
        if let r = d.str("fiat_rate") { fiatRate = Double(r) }
        baseUnit = d.str("base_unit") ?? "BTC"
        watchingOnly = d.bool("watching_only")
        hasLightning = d.bool("has_lightning")
        testnet = d.bool("testnet")
    }
    var total: Int { confirmed + unconfirmed }
}

// MARK: - History / transactions

struct HistoryItem: Identifiable {
    let id: String            // txid
    let amountSat: Int
    let feeSat: Int?
    let height: Int
    let confirmations: Int
    let timestamp: Int?
    let label: String
    let fiat: String?
    var incoming: Bool { amountSat > 0 }
    var isConfirmed: Bool { height > 0 }

    init(_ d: [String: Any]) {
        id = d.str("txid") ?? UUID().uuidString
        amountSat = d.int("amount_sat") ?? 0
        feeSat = d.int("fee_sat")
        height = d.int("height") ?? 0
        confirmations = d.int("confirmations") ?? 0
        timestamp = d.int("timestamp")
        label = d.str("label") ?? ""
        fiat = d.str("fiat")
    }
    var dateString: String { Fmt.date(timestamp) }
}

struct TxIO: Identifiable {
    let id = UUID()
    let address: String
    let valueSat: Int?
    let isMine: Bool
    let isChange: Bool
    init(_ d: [String: Any]) {
        address = d.str("address") ?? d.str("prevout") ?? "?"
        valueSat = d.int("value_sat")
        isMine = d.bool("is_mine")
        isChange = d.bool("is_change")
    }
}

struct BlockTile: Identifiable {
    var id: Int { height }
    let height: Int
    let timestamp: Int?
    let isTxBlock: Bool
    init(_ d: [String: Any]) {
        height = d.int("height") ?? 0
        timestamp = d.int("timestamp")
        isTxBlock = d.bool("is_tx_block")
    }
}

struct TxDetails {
    let txid: String
    let status: String
    var label: String
    let amountSat: Int
    let feeSat: Int?
    let feeRate: String?
    let size: Int
    let vsize: Int
    let height: Int
    let confirmations: Int
    let timestamp: Int?
    let blocks: [BlockTile]
    let rbf: Bool
    let canBump: Bool
    let canCpfp: Bool
    let canCancel: Bool
    let canBroadcast: Bool
    let canRemove: Bool
    let inputs: [TxIO]
    let outputs: [TxIO]
    let hex: String
    let explorerURL: String?

    init(_ d: [String: Any]) {
        txid = d.str("txid") ?? ""
        status = d.str("status") ?? ""
        label = d.str("label") ?? ""
        amountSat = d.int("amount_sat") ?? 0
        feeSat = d.int("fee_sat")
        feeRate = d.str("fee_rate")
        size = d.int("size") ?? 0
        vsize = d.int("vsize") ?? 0
        height = d.int("height") ?? 0
        confirmations = d.int("confirmations") ?? 0
        timestamp = d.int("timestamp")
        blocks = d.arr("blocks").map(BlockTile.init)
        rbf = d.bool("rbf")
        canBump = d.bool("can_bump")
        canCpfp = d.bool("can_cpfp")
        canCancel = d.bool("can_cancel")
        canBroadcast = d.bool("can_broadcast")
        canRemove = d.bool("can_remove")
        inputs = d.arr("inputs").map(TxIO.init)
        outputs = d.arr("outputs").map(TxIO.init)
        hex = d.str("hex") ?? ""
        explorerURL = d.str("explorer_url")
    }
    var isConfirmed: Bool { height > 0 }
    var isIncoming: Bool { amountSat > 0 }
}

// MARK: - Coins / addresses / requests

struct Coin: Identifiable {
    var id: String { outpoint }
    let outpoint: String
    let address: String
    let valueSat: Int
    let confirmations: Int
    let label: String
    var frozenCoin: Bool
    let frozenAddress: Bool
    let spendable: Bool
    init(_ d: [String: Any]) {
        outpoint = d.str("outpoint") ?? ""
        address = d.str("address") ?? ""
        valueSat = d.int("value_sat") ?? 0
        confirmations = d.int("confirmations") ?? 0
        label = d.str("label") ?? ""
        frozenCoin = d.bool("frozen_coin")
        frozenAddress = d.bool("frozen_address")
        spendable = d.bool("spendable")
    }
}

struct AddressItem: Identifiable {
    var id: String { address }
    let address: String
    var label: String
    let balanceSat: Int
    let used: Bool
    var frozen: Bool
    let txCount: Int
    init(_ d: [String: Any]) {
        address = d.str("address") ?? ""
        label = d.str("label") ?? ""
        balanceSat = d.int("balance_sat") ?? 0
        used = d.bool("used")
        frozen = d.bool("frozen")
        txCount = d.int("tx_count") ?? 0
    }
}

struct PaymentRequest: Identifiable {
    let id: String
    let address: String
    let amountSat: Int
    let message: String
    let timestamp: Int
    let expiry: Int
    let statusStr: String
    let uri: String
    init(_ d: [String: Any]) {
        id = d.str("request_id") ?? UUID().uuidString
        address = d.str("address") ?? ""
        amountSat = d.int("amount_sat") ?? 0
        message = d.str("message") ?? ""
        timestamp = d.int("timestamp") ?? 0
        expiry = d.int("expiry") ?? 0
        statusStr = d.str("status_str") ?? ""
        uri = d.str("URI") ?? ""
    }
}

struct FeeOption: Identifiable {
    var id: Int { blocks }
    let blocks: Int
    let satPerVb: Double
    init(_ d: [String: Any]) {
        blocks = d.int("blocks") ?? 0
        satPerVb = (d["sat_per_vb"] as? NSNumber)?.doubleValue ?? 1
    }
    var etaText: String {
        switch blocks {
        case 1: return "next block (~10 min)"
        case 2: return "~20 min"
        case 5: return "~50 min"
        case 10: return "~2 hours"
        case 25: return "~4 hours"
        case 144: return "~1 day"
        default: return "~\(blocks) blocks"
        }
    }
}

struct TxPreview {
    let psbt: String
    let feeSat: Int
    let vsize: Int
    let feeRate: String
    let outputs: [TxIO]
    let rbf: Bool
    init(_ d: [String: Any]) {
        psbt = d.str("psbt") ?? ""
        feeSat = d.int("fee_sat") ?? 0
        vsize = d.int("vsize") ?? 0
        feeRate = d.str("fee_rate") ?? "?"
        outputs = d.arr("outputs").map(TxIO.init)
        rbf = d.bool("rbf")
    }
}

// MARK: - Formatting

enum Fmt {
    static func decimals(_ unit: String) -> Int {
        switch unit { case "BTC": return 8; case "mBTC": return 5; case "bits": return 2; default: return 0 }
    }

    private static func group(_ n: Int) -> String {
        let s = String(n); var out = ""; var c = 0
        for ch in s.reversed() { if c > 0 && c % 3 == 0 { out.append(",") }; out.append(ch); c += 1 }
        return String(out.reversed())
    }

    /// Exact integer-based formatting of satoshis in the chosen base unit.
    static func amount(_ sat: Int, unit: String, signed: Bool = false, withUnit: Bool = false) -> String {
        let dp = decimals(unit)
        let a = sat < 0 ? -sat : sat
        var s: String
        if dp == 0 {
            s = group(a)
        } else {
            var p = 1; for _ in 0..<dp { p *= 10 }
            var frac = String(a % p)
            while frac.count < dp { frac = "0" + frac }
            s = group(a / p) + "." + frac
        }
        if sat < 0 { s = "-" + s } else if signed && sat > 0 { s = "+" + s }
        return withUnit ? s + " " + unit : s
    }

    static func fiat(_ sat: Int, rate: Double?, ccy: String) -> String? {
        guard let rate, rate > 0 else { return nil }
        let v = Double(sat) / 1e8 * rate
        let f = NumberFormatter(); f.numberStyle = .decimal
        f.minimumFractionDigits = 2; f.maximumFractionDigits = 2
        return (f.string(from: NSNumber(value: v)) ?? String(format: "%.2f", v)) + " " + ccy
    }

    static func date(_ ts: Int?) -> String {
        guard let ts, ts > 0 else { return "Unconfirmed" }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    static func time(_ ts: Int?) -> String {
        guard let ts, ts > 0 else { return "" }
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    static func short(_ s: String, head: Int = 10, tail: Int = 8) -> String {
        s.count > head + tail + 1 ? String(s.prefix(head)) + "…" + String(s.suffix(tail)) : s
    }

    /// Parses a user-typed amount in `unit` into satoshis; nil when invalid or has sub-satoshi precision.
    static func parseAmount(_ text: String, unit: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty, let d = Decimal(string: t, locale: Locale(identifier: "en_US_POSIX")), d >= 0 else { return nil }
        var scale = Decimal(1); for _ in 0..<decimals(unit) { scale *= 10 }
        let sats = d * scale
        var rounded = Decimal(); var src = sats
        NSDecimalRound(&rounded, &src, 0, .plain)
        if rounded != sats { return nil }
        return NSDecimalNumber(decimal: rounded).intValue
    }
}
