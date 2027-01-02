import Foundation

/// What has to change in the connection list so that each known account has one connection, under
/// its current account id. Computed without side effects: `ConnectionMigrator` carries it out in the
/// app, and the widget applies it in memory when it runs before the app does.
public struct ConnectionMigration: Codable, Equatable, Sendable {
    public struct Change: Codable, Equatable, Sendable {
        public var provider: Provider
        /// The oldest connection of the account: it stays, with its id.
        public var keptId: String
        public var createdAt: Date
        /// The account's current id.
        public var accountId: String
        /// Connections that become part of the kept one.
        public var mergedIds: [String]

        var keptKey: String { Connection.key(provider, keptId) }
        var mergedKeys: [String] { mergedIds.map { Connection.key(provider, $0) } }
    }

    public var changes: [Change]

    /// nil when there is nothing to do. Connections with an unknown account are never touched.
    public static func plan(_ connections: [Connection], _ directory: MacDirectory) -> ConnectionMigration? {
        struct Account: Hashable { var provider: Provider; var id: String }
        var order: [Account] = []
        var groups: [Account: [Connection]] = [:]
        for c in connections.ordered() {
            guard let id = directory.resolve(c.provider, c.source).account?.id else { continue }
            let account = Account(provider: c.provider, id: id)
            if groups[account] == nil { order.append(account) }
            groups[account, default: []].append(c)
        }
        let changes = order.compactMap { account -> Change? in
            guard let members = groups[account], let kept = members.first,
                  members.count > 1 || kept.source.account?.id != account.id else { return nil }
            return Change(provider: account.provider, keptId: kept.id, createdAt: kept.createdAt, accountId: account.id,
                          mergedIds: members.dropFirst().map(\.id))
        }
        return changes.isEmpty ? nil : ConnectionMigration(changes: changes)
    }

    /// The list after the changes. Applying it again changes nothing, and accounts the user turned
    /// off in the meantime stay off.
    public func apply(to connections: [Connection]) -> [Connection] {
        var list = connections
        for change in changes {
            let ids = Set([change.keptId] + change.mergedIds)
            let members = list.filter { $0.provider == change.provider && ids.contains($0.id) }.ordered()
            guard var kept = members.first else { continue }
            kept.id = change.keptId
            kept.createdAt = change.createdAt
            kept.source.account = MacAccount(id: change.accountId, label: kept.source.account?.label)
            // The user's own name wins over an automatic one; otherwise the oldest connection's stays.
            if let named = members.first(where: { !$0.hasDefaultAlias }) { kept.alias = named.alias }
            kept.showInWidget = members.contains(where: \.showInWidget)
            list.removeAll { $0.provider == change.provider && ids.contains($0.id) }
            list.append(kept)
        }
        return list.ordered()
    }

    /// The cached states after the changes: a kept connection takes the newest values of those merged
    /// into it. `accountIds` is the history account per kept key, when known.
    func apply(to envelope: SnapshotEnvelope, accountIds: [String: String] = [:]) -> SnapshotEnvelope {
        var out = envelope
        for change in changes where !change.mergedIds.isEmpty {
            let merged = Set(change.mergedKeys)
            guard out.providers.contains(where: { merged.contains($0.connectionKey) }) else { continue }
            let members = out.providers.filter { $0.connectionKey == change.keptKey }
                + out.providers.filter { merged.contains($0.connectionKey) }
            var kept = members[0]
            if kept.status != .ok, members.contains(where: { $0.status == .ok }) {
                kept.status = .ok
                kept.error = nil
            }
            kept.connectionId = change.keptId
            kept.accountId = accountIds[change.keptKey] ?? kept.accountId
            kept.snapshot = members.compactMap(\.snapshot).max { $0.fetchedAt < $1.fetchedAt }
            kept.snapshot?.accountId = kept.accountId
            kept.lastSuccessAt = kept.snapshot?.fetchedAt
            kept.lastAttemptAt = members.compactMap(\.lastAttemptAt).max()
            out.providers.removeAll { $0.connectionKey == change.keptKey || merged.contains($0.connectionKey) }
            out.providers.append(kept)
        }
        out.providers.sort { $0.provider != $1.provider ? $0.provider < $1.provider : $0.connectionId < $1.connectionId }
        return out
    }
}

/// Keys of connections that were merged into another one → the key that stayed
/// (`<AppGroup>/connection-map-v1.json`). A widget set up with an old key keeps showing that account.
/// Written only by the app.
public struct ConnectionMap: Codable, Equatable, Sendable {
    public static let fileName = "connection-map-v1.json"
    var version = 1
    public private(set) var replaced: [String: String] = [:]

    public init() {}

    public func adding(_ migration: ConnectionMigration) -> ConnectionMap {
        var map = self
        for change in migration.changes {
            map.replaced[change.keptKey] = nil // a key that stays never points elsewhere
            for key in change.mergedKeys { map.replaced[key] = change.keptKey }
        }
        return map
    }

    /// The key to use for `key`. One that is still listed in `known` is itself, so the map may be
    /// written before the connection list.
    public func resolve(_ key: String, known: Set<String> = []) -> String {
        var key = key
        var seen: Set<String> = [key]
        while !known.contains(key), let next = replaced[key], seen.insert(next).inserted { key = next }
        return key
    }

    /// Empty when there is no file yet.
    public static func read(directory: URL) -> ConnectionMap {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
              let map = try? JSONCoding.decoder().decode(ConnectionMap.self, from: data) else { return ConnectionMap() }
        return map
    }

    func save(directory: URL) throws {
        try JSONCoding.encoder().encode(self).write(
            to: directory.appendingPathComponent(Self.fileName),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Carries out connection migrations. App only.
///
/// Order: backup of the connection list, a record of the planned changes, history, widget map and
/// connection list, cache, and the record marked finished. Each step can be repeated without harm, so
/// a run cut short anywhere is finished from its record the next time, even without iCloud.
public actor ConnectionMigrator {
    enum Step: CaseIterable, Sendable { case backup, record, history, map, connections, cache, finish }

    struct Record: Codable, Equatable {
        var version = 1
        var startedAt: Date
        var finishedAt: Date?
        /// File name of the connection list as it was before.
        var backup: String
        var migration: ConnectionMigration
    }

    static let recordName = "connection-migration-v1.json"

    private let connections: ConnectionStore
    private let history: HistoryStore
    private let cache: SnapshotCache
    private let now: @Sendable () -> Date
    /// Lets tests stop a run before any step.
    private let willRun: @Sendable (Step) throws -> Void
    private var last: Task<Bool, Error>?

    private var directory: URL { connections.fileURL.deletingLastPathComponent() }
    private var recordURL: URL { directory.appendingPathComponent(Self.recordName) }

    public init(connections: ConnectionStore, history: HistoryStore, cache: SnapshotCache,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(connections: connections, history: history, cache: cache, now: now, willRun: { _ in })
    }

    init(connections: ConnectionStore, history: HistoryStore, cache: SnapshotCache, now: @escaping @Sendable () -> Date,
         willRun: @escaping @Sendable (Step) throws -> Void) {
        self.connections = connections
        self.history = history
        self.cache = cache
        self.now = now
        self.willRun = willRun
    }

    /// Finishes a run that was cut short, then brings the connection list in line with `payloads`.
    /// Pass none to do only what needs no iCloud. Returns whether anything changed.
    @discardableResult
    public func migrate(_ payloads: [CompanionPayload] = []) async throws -> Bool {
        // One at a time: a second refresh may ask while the first waits for history.
        let previous = last
        let run = Task {
            _ = try? await previous?.value
            return try await self.perform(MacDirectory(payloads))
        }
        last = run
        return try await run.value
    }

    /// The connection list as saved now.
    func current() -> [Connection]? { connections.readIfPresent() }

    private func perform(_ macs: MacDirectory) async throws -> Bool {
        var changed = false
        if let pending = readRecord(), pending.finishedAt == nil {
            try await carryOut(pending)
            changed = true
        }
        guard let list = connections.readIfPresent(), let migration = ConnectionMigration.plan(list, macs) else { return changed }
        let startedAt = now()
        try willRun(.backup)
        let backup = "connections-v1.backup-\(Int(startedAt.timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json"
        try write(Data(contentsOf: connections.fileURL), to: directory.appendingPathComponent(backup))
        let record = Record(startedAt: startedAt, backup: backup, migration: migration)
        try willRun(.record)
        try save(record)
        try await carryOut(record)
        return true
    }

    private func carryOut(_ record: Record) async throws {
        let migration = record.migration
        try willRun(.history)
        // A list that can't be read now must not be replaced by an empty one.
        guard let list = connections.readIfPresent() else { throw CocoaError(.fileReadUnknown) }
        let listed = Set(list.map(\.key))
        var accountIds: [String: String] = [:]
        for change in migration.changes where !change.mergedIds.isEmpty {
            // Turned off since: nothing to merge into.
            guard !listed.isDisjoint(with: [change.keptKey] + change.mergedKeys) else { continue }
            accountIds[change.keptKey] = try await history.mergeConnections(
                provider: change.provider, from: change.mergedIds, into: change.keptId, now: record.startedAt)
        }
        // The map first: until the list is saved, old keys are still listed and resolve to themselves.
        try willRun(.map)
        try ConnectionMap.read(directory: directory).adding(migration).save(directory: directory)
        try willRun(.connections)
        try connections.update { migration.apply(to: $0) }
        try willRun(.cache)
        try cache.update(generatedAt: now()) { migration.apply(to: $0, accountIds: accountIds) }
        try willRun(.finish)
        var finished = record
        finished.finishedAt = now()
        try save(finished)
    }

    func readRecord() -> Record? {
        (try? Data(contentsOf: recordURL)).flatMap { try? JSONCoding.decoder().decode(Record.self, from: $0) }
    }

    private func save(_ record: Record) throws { try write(JSONCoding.encoder().encode(record), to: recordURL) }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
