import Foundation

struct RPCError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Minimal JSON-RPC 2.0 client for the loopback Electrum daemon.
final class RPCClient: @unchecked Sendable {
    private struct Info: Decodable { let port: Int; let user: String; let password: String }

    private let infoURL: URL
    private var info: Info?
    private var counter = 0
    private let lock = NSLock()
    private let session: URLSession

    init(dataDir: URL) {
        infoURL = dataDir.appendingPathComponent("rpc_info.json")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 120
        session = URLSession(configuration: cfg)
    }

    func waitUntilReady(timeout: TimeInterval = 90) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: infoURL),
               let i = try? JSONDecoder().decode(Info.self, from: data) {
                lock.withLock { info = i }
                if (try? await call("ping")) as? Bool == true { return }
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        throw RPCError(message: "The Electrum core did not start in time.")
    }

    @discardableResult
    func call(_ method: String, _ params: [String: Any] = [:]) async throws -> Any {
        let (info, id): (Info, Int) = try lock.withLock {
            guard let info = self.info else { throw RPCError(message: "Core not ready") }
            counter += 1
            return (info, counter)
        }

        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(info.port)/")!)
        req.httpMethod = "POST"
        let token = Data("\(info.user):\(info.password)".utf8).base64EncodedString()
        req.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "method": method, "params": params,
        ] as [String: Any])

        let (data, _) = try await session.data(for: req)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RPCError(message: "Bad response from core")
        }
        if let err = obj["error"] as? [String: Any] {
            throw RPCError(message: (err["message"] as? String) ?? "Unknown error")
        }
        return obj["result"] ?? NSNull()
    }
}
