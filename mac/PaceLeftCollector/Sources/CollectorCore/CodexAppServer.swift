import PaceLeftKit
import Foundation

/// Newline-delimited JSON channel to an App Server process.
public protocol JSONLineChannel: Sendable {
    func send(_ line: Data) async throws
    /// Next line, or nil at end of stream.
    func nextLine() async throws -> Data?
    func close() async
}

public enum CodexAppServerError: Error, Equatable, Sendable {
    case codexNotFound
    case launchFailed
    case closed
    case timeout
    /// JSON-RPC error. Only the numeric code is kept; provider text is not stored or printed.
    case rpcError(code: Int)
    case malformedResponse

    public var safeMessage: String {
        switch self {
        case .codexNotFound: "Codex CLI not found. Install it, or pass --codex <path>."
        case .launchFailed: "Couldn't start the Codex App Server."
        case .closed: "The Codex App Server closed the connection."
        case .timeout: "The Codex App Server didn't answer in time."
        case .rpcError(let code): "The Codex App Server returned an error (code \(code)). If you're signed out, run `codex login` in Terminal."
        case .malformedResponse: "Couldn't read the Codex App Server's response."
        }
    }
}

/// Read-only client for the documented App Server methods PaceLeft uses:
/// `initialize`, `account/rateLimits/read`, `account/read` (which account it is) and the `account/rateLimits/updated` notification.
/// It never calls login, logout, token refresh or any method that spends or changes anything.
public actor CodexAppServerClient {
    public static let readMethods: Set<String> = ["initialize", "account/rateLimits/read", "account/read"]
    public static let updateNotification = "account/rateLimits/updated"

    private let channel: JSONLineChannel
    private let timeout: Duration
    private var nextId = 1
    private var initialized = false
    /// Notifications seen while waiting for a response.
    private var pendingUpdates = 0

    public init(channel: JSONLineChannel, timeout: Duration = .seconds(20)) {
        self.channel = channel
        self.timeout = timeout
    }

    public func initialize(clientVersion: String) async throws {
        guard !initialized else { return }
        _ = try await request("initialize", params: [
            "clientInfo": ["name": "paceleft_collector", "title": "PaceLeft Collector", "version": clientVersion],
            "capabilities": ["experimentalApi": false],
        ])
        try await notify("initialized")
        initialized = true
    }

    /// Raw `account/rateLimits/read` result, for the normalizer only. Callers must not log or store it.
    public func readRateLimits() async throws -> Data {
        let result = try await request("account/rateLimits/read", params: ["excludeResetCreditDetails": true])
        return result
    }

    /// The signed-in account, to keep accounts apart; nil when it can't be told. Doesn't refresh
    /// the CLI's token.
    public func readAccount() async -> AccountIdentity? {
        (try? await request("account/read", params: ["refreshToken": false])).flatMap(AccountIdentity.codexAccount)
    }

    /// Waits for the next `account/rateLimits/updated` notification. Returns false at end of stream.
    public func waitForUpdate() async throws -> Bool {
        if pendingUpdates > 0 {
            pendingUpdates = 0
            return true
        }
        while let message = try await channel.nextLine() {
            guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else { continue }
            if object["method"] as? String == Self.updateNotification, object["id"] == nil { return true }
        }
        return false
    }

    public func close() async { await channel.close() }

    // MARK: JSON-RPC

    private func notify(_ method: String) async throws {
        try await channel.send(try JSONSerialization.data(withJSONObject: ["method": method]))
    }

    private func request(_ method: String, params: [String: Any]) async throws -> Data {
        precondition(Self.readMethods.contains(method), "collector only calls read methods")
        let id = nextId
        nextId += 1
        let body: [String: Any] = ["id": id, "method": method, "params": params]
        try await channel.send(try JSONSerialization.data(withJSONObject: body))

        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            guard ContinuousClock.now < deadline else { throw CodexAppServerError.timeout }
            let line = try await withDeadline(deadline) { try await self.channel.nextLine() }
            guard let line else { throw CodexAppServerError.closed }
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if object["id"] == nil {
                if object["method"] as? String == Self.updateNotification { pendingUpdates += 1 }
                continue
            }
            // Requests from the server (they carry both id and method) are not ours to answer.
            if object["method"] != nil { continue }
            guard (object["id"] as? Int) == id else { continue }
            if let error = object["error"] as? [String: Any] {
                throw CodexAppServerError.rpcError(code: error["code"] as? Int ?? 0)
            }
            guard let result = object["result"], JSONSerialization.isValidJSONObject(result) else {
                throw CodexAppServerError.malformedResponse
            }
            return try JSONSerialization.data(withJSONObject: result)
        }
    }

    private func withDeadline<T: Sendable>(_ deadline: ContinuousClock.Instant,
                                           _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await op() }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else { throw CodexAppServerError.timeout }
            return value
        }
    }
}

// MARK: - Process channel

/// Runs `codex app-server` over stdio. stderr is discarded so nothing the server logs ends up
/// in PaceLeft's output.
public final class CodexProcessChannel: JSONLineChannel, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lines: AsyncThrowingStream<Data, Error>
    private let lock = NSLock()
    private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator

    public init(codexPath: String) throws {
        process.executableURL = URL(fileURLWithPath: codexPath)
        process.arguments = ["app-server"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let handle = output.fileHandleForReading
        lines = AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var buffer = Data()
                    for try await byte in handle.bytes {
                        if byte == 0x0A {
                            if !buffer.isEmpty { continuation.yield(buffer) }
                            buffer.removeAll(keepingCapacity: true)
                        } else {
                            buffer.append(byte)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        iterator = lines.makeAsyncIterator()
        do { try process.run() } catch { throw CodexAppServerError.launchFailed }
    }

    public func send(_ line: Data) async throws {
        var data = line
        data.append(0x0A)
        do { try input.fileHandleForWriting.write(contentsOf: data) } catch { throw CodexAppServerError.closed }
    }

    public func nextLine() async throws -> Data? {
        var it = lock.withLock { iterator }
        let value = try await it.next()
        lock.withLock { iterator = it }
        return value
    }

    public func close() async {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    /// `codex` on PATH, plus the usual install locations GUI apps don't inherit.
    public static func locateCodex(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let pathDirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "\(NSHomeDirectory())/.local/bin"]
        for dir in pathDirs + extra {
            let candidate = (dir as NSString).appendingPathComponent("codex")
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}

// MARK: - Collection

public enum CodexCollector {
    /// One read: normalize and store. Returns the stored snapshot.
    public static func collectOnce(client: CodexAppServerClient, store: ObservationStore,
                                   now: @Sendable () -> Date = { Date() }) async throws -> UsageSnapshot {
        let raw = try await client.readRateLimits()
        let usage = try CompanionNormalizer.codexAppServer(raw)
        let account = store.account(await client.readAccount())
        let snapshot = ObservationStore.snapshot(.codex, usage, at: now(), account: account)
        try store.record(snapshot, origin: .appServer)
        return snapshot
    }
}
