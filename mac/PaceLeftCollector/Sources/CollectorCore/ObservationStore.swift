import PaceLeftKit
import Foundation

/// Where an observation came from.
public enum ObservationOrigin: String, Codable, Sendable {
    /// Claude Code's status line, while the CLI runs.
    case statusLine
    /// The Codex App Server.
    case appServer
    /// A CLI's own usage command (`claude -p "/usage"`, `grok usage --json`).
    case cliUsage
}

/// Local store for quota observations: the latest snapshot per provider and account plus an append-only
/// history, per account. Holds percentages, reset times, observation times, and for each account a
/// salted hash and a masked label. Never credentials, the provider's account ids, full emails, prompts, transcripts or raw payloads.
public struct ObservationStore: Sendable {
    public let directory: URL
    /// A new history line is written when values change, or at most this often when they don't.
    public var historyInterval: TimeInterval = 300

    public init(directory: URL) {
        self.directory = directory
    }

    /// `$PACELEFT_COLLECTOR_HOME`, else `~/Library/Application Support/PaceLeft/Collector`.
    public static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["PACELEFT_COLLECTOR_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PaceLeft/Collector", isDirectory: true)
    }

    var latestURL: URL { directory.appendingPathComponent("latest.json") }
    var historyURL: URL { directory.appendingPathComponent("observations.jsonl") }
    var lockURL: URL { directory.appendingPathComponent(".lock") }
    var originsURL: URL { directory.appendingPathComponent("latest-origin.json") }

    var accountsURL: URL { directory.appendingPathComponent("accounts.json") }
    var saltURL: URL { directory.appendingPathComponent("account-salt") }

    /// Account id of a snapshot whose account couldn't be told.
    public static let unknownAccount = "local"

    /// Builds the snapshot a companion source stores. The account id is this Mac's salted hash (or
    /// the fixed unknown slot), never an id the provider returned.
    public static func snapshot(_ provider: Provider, _ usage: NormalizedUsage, at date: Date,
                                account: MacAccount? = nil) -> UsageSnapshot {
        UsageSnapshot(provider: provider, accountId: account?.id ?? unknownAccount, plan: usage.plan, source: .external,
                      fetchedAt: date, sourceUpdatedAt: usage.sourceUpdatedAt, windows: usage.windows)
    }

    /// Key of a provider's account in the store: "claude.<hash>", or "claude" when unknown.
    public static func slot(_ snapshot: UsageSnapshot) -> String {
        snapshot.accountId == unknownAccount ? snapshot.provider.rawValue : "\(snapshot.provider.rawValue).\(snapshot.accountId)"
    }

    // MARK: Accounts

    /// Turns what a provider said about the account into what may be stored, and remembers its label.
    public func account(_ identity: AccountIdentity?) -> MacAccount? {
        guard let identity, (try? ensureDirectory()) != nil else { return nil }
        return try? withLock {
            let salt: Data
            if let existing = try? Data(contentsOf: saltURL), existing.count == 32 {
                salt = existing
            } else {
                salt = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
                try write(salt, to: saltURL)
            }
            let account = identity.account(SubjectHasher(salt: salt))
            var labels = accountLabels()
            if labels[account.id] != account.label {
                labels[account.id] = account.label
                try write(Self.encoder(pretty: true).encode(labels), to: accountsURL)
            }
            return account
        }
    }

    /// The account of a stored snapshot; nil when it wasn't known.
    public func account(of snapshot: UsageSnapshot) -> MacAccount? {
        snapshot.accountId == Self.unknownAccount ? nil
            : MacAccount(id: snapshot.accountId, label: accountLabels()[snapshot.accountId])
    }

    private func accountLabels() -> [String: String] {
        (try? Data(contentsOf: accountsURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    /// Drops an account's latest values (history stays). It comes back with its next observation.
    public func forget(slot: String) throws {
        try withLock {
            var latest = try loadLatest(), origins = loadOrigins()
            latest[slot] = nil
            origins[slot] = nil
            try write(Self.encoder(pretty: true).encode(latest), to: latestURL)
            try write(Self.encoder(pretty: true).encode(origins), to: originsURL)
        }
    }

    public enum RecordResult: Equatable, Sendable {
        case recorded(historyAppended: Bool)
    }

    /// Records an observation. Several sources may report the same account (Claude: status line,
    /// direct sign-in, CLI check); the newest observation stays latest, an older one only goes to
    /// history. `origin` says which source it came from, for display.
    @discardableResult
    public func record(_ snapshot: UsageSnapshot, origin: ObservationOrigin? = nil) throws -> RecordResult {
        try ensureDirectory()
        return try withLock {
            var latest = try loadLatest()
            let slot = Self.slot(snapshot)
            let previous = latest[slot]
            if let previous, previous.fetchedAt > snapshot.fetchedAt {
                var line = try Self.encoder(pretty: false).encode(snapshot)
                line.append(0x0A)
                try append(line, to: historyURL)
                return .recorded(historyAppended: true)
            }
            latest[slot] = snapshot
            var origins = loadOrigins()
            // Once an account is known, older values that could be any account's are not shown.
            let unknown = snapshot.provider.rawValue
            if slot != unknown, let old = latest[unknown], old.fetchedAt <= snapshot.fetchedAt {
                latest[unknown] = nil
                origins[unknown] = nil
            }
            try write(Self.encoder(pretty: true).encode(latest), to: latestURL)
            origins[slot] = origin?.rawValue
            try write(Self.encoder(pretty: true).encode(origins), to: originsURL)

            let changed = previous.map { !Self.sameValues($0, snapshot) } ?? true
            let stale = previous.map { snapshot.fetchedAt.timeIntervalSince($0.fetchedAt) >= historyInterval } ?? true
            guard changed || stale || !FileManager.default.fileExists(atPath: historyURL.path) else {
                return .recorded(historyAppended: false)
            }
            var line = try Self.encoder(pretty: false).encode(snapshot)
            line.append(0x0A)
            try append(line, to: historyURL)
            return .recorded(historyAppended: true)
        }
    }

    public func loadLatest() throws -> [String: UsageSnapshot] {
        guard let data = try? Data(contentsOf: latestURL) else { return [:] }
        return (try? Self.decoder().decode([String: UsageSnapshot].self, from: data)) ?? [:]
    }

    /// Which source each account's latest observation came from (nil when unknown).
    public func loadOrigins() -> [String: String] {
        guard let data = try? Data(contentsOf: originsURL) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    public func origin(slot: String) -> ObservationOrigin? {
        loadOrigins()[slot].flatMap(ObservationOrigin.init(rawValue:))
    }

    /// Source of the provider's newest observation, from any account.
    public func origin(_ provider: Provider) -> ObservationOrigin? {
        (try? latest(provider)).flatMap { $0 }.flatMap { origin(slot: Self.slot($0)) }
    }

    /// The provider's newest observation, from any account.
    public func latest(_ provider: Provider) throws -> UsageSnapshot? {
        try loadLatest().values.filter { $0.provider == provider }.max { $0.fetchedAt < $1.fetchedAt }
    }

    public func history() throws -> [UsageSnapshot] {
        guard let data = try? Data(contentsOf: historyURL) else { return [] }
        let decoder = Self.decoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(UsageSnapshot.self, from: Data($0)) }
    }

    // MARK: Helpers

    static func sameValues(_ a: UsageSnapshot, _ b: UsageSnapshot) -> Bool {
        func key(_ s: UsageSnapshot) -> [String] {
            s.windows.map { "\($0.id)|\($0.usedPercent ?? -1)|\($0.resetsAt?.timeIntervalSince1970 ?? -1)" }.sorted()
        }
        return a.plan == b.plan && key(a) == key(b)
    }

    static func encoder(pretty: Bool) -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func ensureDirectoryPublic() throws { try ensureDirectory() }

    func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func append(_ data: Data, to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// Several Claude Code sessions can run the status line at once; serialize writers.
    func withLock<T>(_ body: () throws -> T) throws -> T {
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return try body() }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
