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
    var movesURL: URL { directory.appendingPathComponent("account-moves.json") }
    var cliAccountURL: URL { directory.appendingPathComponent("claude-cli-account.json") }

    /// Account id of a snapshot whose account couldn't be told.
    public static let unknownAccount = "local"

    /// Builds the snapshot a companion source stores. The account id is a salted hash (or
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
        return try? withLock { try lockedAccount(identity) }
    }

    /// `account(_:)` for a caller that holds the lock.
    func lockedAccount(_ identity: AccountIdentity) throws -> MacAccount {
        let account = identity.account(SubjectHasher(salt: try lockedSalt()))
        if var moves = try? loadMoves(), !moves.retiredSalts.isEmpty {
            let before = moves
            moves.observe(identity, id: account.id)
            // First the moves: from here on every read uses the new id, whether or not the rest is written.
            if moves != before { try write(Self.encoder(pretty: true).encode(moves), to: movesURL) }
            let stored = rawLatest(), values = current()
            if stored != values.latest {
                try write(Self.encoder(pretty: true).encode(values.latest), to: latestURL)
                try write(Self.encoder(pretty: true).encode(values.origins), to: originsURL)
            }
        }
        var labels = accountLabels()
        labels[account.id] = account.label
        if labels != rawLabels() { try write(Self.encoder(pretty: true).encode(labels), to: accountsURL) }
        return account
    }

    /// The account of a stored snapshot; nil when it wasn't known.
    public func account(of snapshot: UsageSnapshot) -> MacAccount? {
        guard snapshot.accountId != Self.unknownAccount else { return nil }
        let id = readMoves().resolve(snapshot.provider, snapshot.accountId)
        return MacAccount(id: id, label: accountLabels()[id])
    }

    private func rawLabels() -> [String: String] {
        (try? Data(contentsOf: accountsURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    private func accountLabels() -> [String: String] {
        var labels = rawLabels()
        for move in readMoves().moves {
            guard let label = labels.removeValue(forKey: move.from) else { continue }
            if labels[move.to] == nil { labels[move.to] = label }
        }
        return labels
    }

    // MARK: Salt

    /// The salt this Mac hashes accounts with, made now if there is none.
    public func localSalt() throws -> Data {
        try ensureDirectory()
        return try withLock { try lockedSalt() }
    }

    private func storedSalt() throws -> Data? {
        // Unreadable isn't missing: replacing the salt would change every account's id.
        guard FileManager.default.fileExists(atPath: saltURL.path) else { return nil }
        let salt = try Data(contentsOf: saltURL)
        return salt.count == SharedSalt.length ? salt : nil
    }

    private func lockedSalt() throws -> Data {
        if let salt = try storedSalt() { return salt }
        let salt = Data((0..<SharedSalt.length).map { _ in UInt8.random(in: .min ... .max) })
        try write(salt, to: saltURL)
        return salt
    }

    /// Hashes accounts with `salt` from now on, here and in the status line's process. Returns false
    /// when this Mac already does. Keeps the old salt so that accounts can move (`AccountMoves`), after
    /// copying everything that can change to `backups/`, with `extra` files from the caller.
    public func adoptSalt(_ salt: Data, backingUp extra: [String: Data] = [:], now: Date = Date()) throws -> Bool {
        guard salt.count == SharedSalt.length else { throw CocoaError(.coderInvalidValue) }
        try ensureDirectory()
        return try withLock(required: true) {
            let old = try storedSalt()
            guard old != salt else { return false }
            if let old {
                var moves = try loadMoves()
                try backUp(extra, now: now)
                moves.retire(old, for: salt, used: Set(rawLabels().keys)
                    .union(rawLatest().values.map(\.accountId)).union(rawHistory().map(\.accountId))
                    .subtracting([Self.unknownAccount]))
                // Before the salt: cut short between the two, this runs again with nothing lost.
                try write(Self.encoder(pretty: true).encode(moves), to: movesURL)
            }
            // Holds ids made with the old salt.
            if FileManager.default.fileExists(atPath: cliAccountURL.path) { try FileManager.default.removeItem(at: cliAccountURL) }
            try write(salt, to: saltURL)
            return true
        }
    }

    private func backUp(_ extra: [String: Data], now: Date) throws {
        let folder = directory.appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("accounts-\(Int(now.timeIntervalSince1970))-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for url in [saltURL, movesURL, latestURL, originsURL, accountsURL, historyURL] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
        }
        for (name, data) in extra { try write(data, to: folder.appendingPathComponent(name)) }
    }

    // MARK: Moved accounts

    private func loadMoves() throws -> AccountMoves {
        guard FileManager.default.fileExists(atPath: movesURL.path) else { return AccountMoves() }
        return try Self.decoder().decode(AccountMoves.self, from: Data(contentsOf: movesURL))
    }

    func readMoves() -> AccountMoves { (try? loadMoves()) ?? AccountMoves() }

    /// Slots whose account has a new id → the slot it has now.
    func movedSlots() -> [String: String] {
        Dictionary(readMoves().moves.map { ("\($0.provider.rawValue).\($0.from)", "\($0.provider.rawValue).\($0.to)") },
                   uniquingKeysWith: { a, _ in a })
    }

    /// Drops an account's latest values (history stays). It comes back with its next observation.
    public func forget(slot: String) throws {
        try withLock {
            var (latest, origins) = current()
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
            var snapshot = snapshot
            if var moves = try? loadMoves() {
                // The account may have moved between telling it and now.
                snapshot.accountId = moves.resolve(snapshot.provider, snapshot.accountId)
                if moves.isStale(snapshot.provider, snapshot.accountId) {
                    // Told just before the salt changed. Kept in history, which follows the account once
                    // it is observed again; the latest values don't go back to an old id.
                    if moves.used.insert(snapshot.accountId).inserted {
                        try write(Self.encoder(pretty: true).encode(moves), to: movesURL)
                    }
                    try appendHistory(snapshot)
                    return .recorded(historyAppended: true)
                }
            }
            var (latest, origins) = current()
            let slot = Self.slot(snapshot)
            let previous = latest[slot]
            if let previous, previous.fetchedAt > snapshot.fetchedAt {
                try appendHistory(snapshot)
                return .recorded(historyAppended: true)
            }
            latest[slot] = snapshot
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
            try appendHistory(snapshot)
            return .recorded(historyAppended: true)
        }
    }

    public func loadLatest() throws -> [String: UsageSnapshot] { current().latest }

    /// Which source each account's latest observation came from (nil when unknown).
    public func loadOrigins() -> [String: String] { current().origins }

    private func rawLatest() -> [String: UsageSnapshot] {
        guard let data = try? Data(contentsOf: latestURL) else { return [:] }
        return (try? Self.decoder().decode([String: UsageSnapshot].self, from: data)) ?? [:]
    }

    /// The latest values and their origins, under each account's current id. Where values are stored
    /// under both an old and the current id, the newer ones count.
    private func current() -> (latest: [String: UsageSnapshot], origins: [String: String]) {
        var latest = rawLatest()
        var origins = (try? Data(contentsOf: originsURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        for (old, new) in movedSlots() {
            let origin = origins.removeValue(forKey: old)
            guard var snapshot = latest.removeValue(forKey: old) else { continue }
            if let there = latest[new], there.fetchedAt >= snapshot.fetchedAt { continue }
            snapshot.accountId = String(new.dropFirst(snapshot.provider.rawValue.count + 1))
            latest[new] = snapshot
            origins[new] = origin
        }
        return (latest, origins)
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

    /// Every stored observation, under each account's current id. The file itself is never rewritten.
    public func history() throws -> [UsageSnapshot] {
        let moves = readMoves()
        return rawHistory().map {
            var snapshot = $0
            snapshot.accountId = moves.resolve($0.provider, $0.accountId)
            return snapshot
        }
    }

    private func rawHistory() -> [UsageSnapshot] {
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

    private func appendHistory(_ snapshot: UsageSnapshot) throws {
        var line = try Self.encoder(pretty: false).encode(snapshot)
        line.append(0x0A)
        try append(line, to: historyURL)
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

    /// Several Claude Code sessions can run the status line at once, next to the app; serialize writers.
    /// Not reentrant. With `required`, fails instead of running without the lock.
    func withLock<T>(required: Bool = false, _ body: () throws -> T) throws -> T {
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            if required { throw CocoaError(.fileLocking) }
            return try body()
        }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            if required { throw CocoaError(.fileLocking) }
            break
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
