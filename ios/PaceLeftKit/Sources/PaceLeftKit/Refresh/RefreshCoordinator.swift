import Foundation

/// Reads what the Macs put in iCloud, writes history, and only then publishes the App Group cache.
/// Only the app process refreshes (foreground, background task and the widget's refresh button);
/// the widget never writes the cache or history.
public actor RefreshCoordinator {
    /// A value older than this is shown as stale.
    private let freshForSeconds: Int
    private let history: HistoryStore
    private let cache: SnapshotCache
    private let diagnostics: DiagnosticsLog?
    private let now: @Sendable () -> Date

    public init(history: HistoryStore, cache: SnapshotCache, diagnostics: DiagnosticsLog? = nil,
                freshForSeconds: Int = FreshnessEvaluator.freshForSeconds, now: @escaping @Sendable () -> Date = { Date() }) {
        self.history = history
        self.cache = cache
        self.diagnostics = diagnostics
        self.freshForSeconds = freshForSeconds
        self.now = now
    }

    // MARK: Refresh

    /// One account's values on one Mac, as last read from iCloud.
    public struct MacFeed: Sendable, Hashable {
        public var provider: Provider
        public var source: MacSource
        public var observedAt: Date
        public var plan: String?

        public init(provider: Provider, source: MacSource, observedAt: Date, plan: String? = nil) {
            self.provider = provider
            self.source = source
            self.observedAt = observedAt
            self.plan = plan
        }
    }

    public struct Result: Sendable {
        /// States published, one per connection.
        public var states: [ProviderState] = []
        /// Connections whose account the Mac could tell only later. The caller saves them.
        public var updated: [Connection] = []
        /// Every Mac account iCloud holds, for choosing what to receive. None is shown on its own.
        public var feeds: [MacFeed] = []
        /// false when iCloud couldn't be read (then `feeds` is empty, not "no Macs").
        public var succeeded = true
    }

    /// Reads every Mac's latest observations and publishes them for `connections`. Others are only
    /// listed in `feeds`: the user turns each one on. History keeps each Mac observation once, under
    /// the Mac's observation id, with the time the Mac observed it. When iCloud can't be read the
    /// connections show the error and keep their last values; one whose record is no longer in
    /// iCloud keeps its last values with a "stopped sending" error.
    public func refresh(from source: CompanionSource, connections: [Connection],
                        trigger: RefreshTrigger = .manual) async -> Result {
        let attemptedAt = now()
        let payloads: [CompanionPayload]
        do {
            payloads = try await source.fetchAll()
        } catch {
            var states: [ProviderState] = []
            for c in connections {
                states.append(await fail(c, accountId: await accountId(c, attemptedAt), error.safeError, attemptedAt, trigger))
            }
            return Result(states: states, succeeded: false)
        }
        var result = Result()
        result.feeds = Self.feeds(payloads)
        for original in connections {
            var c = original
            if let source = accountNowKnown(c, feeds: result.feeds, connections: connections) {
                if c.alias == Connection.cleanAlias(c.source.deviceName), let label = source.account?.label {
                    c.alias = Connection.cleanAlias(label)
                }
                c.source = source
                result.updated.append(c)
            }
            let accountId = await accountId(c, attemptedAt)
            guard let payload = payloads.filter({ $0.provider == c.provider && $0.source.isSameSource(as: c.source) })
                    .max(by: { $0.observedAt < $1.observedAt }) else {
                // iCloud was read and this record is gone: the Mac stopped sending and removed it.
                result.states.append(await fail(c, accountId: accountId, SafeError(code: .sourceStopped), attemptedAt, trigger))
                continue
            }
            let snapshot = payload.snapshot(accountId: accountId)
            let state = ProviderState(provider: c.provider, accountId: accountId, status: .ok, lastAttemptAt: attemptedAt,
                                      lastSuccessAt: snapshot.fetchedAt, freshForSeconds: freshForSeconds,
                                      snapshot: snapshot, connectionId: c.id)
            let record = accountId.isEmpty ? nil : RefreshRecord(observationId: payload.observationId, accountId: accountId,
                                                                  provider: c.provider, attemptedAt: snapshot.fetchedAt,
                                                                  status: .ok, snapshot: snapshot)
            result.states.append(await publish(state, record: record))
            await diagnostics?.append(DiagnosticEvent(at: attemptedAt, kind: .fetch, provider: c.provider, trigger: trigger, status: .ok,
                                                      oldValue: FreshnessEvaluator.isOld(payload.observedAt, now: attemptedAt,
                                                                                           freshForSeconds: freshForSeconds)))
        }
        return result
    }

    private static func feeds(_ payloads: [CompanionPayload]) -> [MacFeed] {
        var feeds: [MacFeed] = []
        // The newest name a Mac reported wins if it was renamed.
        for p in payloads.sorted(by: { $0.observedAt < $1.observedAt }) {
            feeds.removeAll { $0.provider == p.provider && $0.source.isSameSource(as: p.source) }
            feeds.append(MacFeed(provider: p.provider, source: p.source, observedAt: p.observedAt, plan: p.plan))
        }
        return feeds.sorted {
            let a = ($0.source.deviceName, $0.provider.rawValue, $0.source.account?.label ?? "")
            return a < ($1.source.deviceName, $1.provider.rawValue, $1.source.account?.label ?? "")
        }
    }

    /// A connection turned on while the Mac couldn't tell the account takes the account once the
    /// Mac can, if there is only one it can be. With several it isn't guessed: the user picks.
    private func accountNowKnown(_ c: Connection, feeds: [MacFeed], connections: [Connection]) -> MacSource? {
        guard c.source.account == nil,
              !feeds.contains(where: { $0.provider == c.provider && $0.source.isSameSource(as: c.source) }) else { return nil }
        let options = feeds.filter { $0.provider == c.provider && $0.source.deviceId == c.source.deviceId }
        guard options.count == 1, let feed = options.first,
              !connections.contains(where: { $0.provider == feed.provider && $0.source.isSameSource(as: feed.source) }) else { return nil }
        return feed.source
    }

    private func accountId(_ c: Connection, _ at: Date) async -> String {
        (try? await history.resolveAccount(provider: c.provider, connectionId: c.id, now: at)) ?? ""
    }

    private func fail(_ c: Connection, accountId: String, _ error: SafeError, _ at: Date,
                      _ trigger: RefreshTrigger) async -> ProviderState {
        await diagnostics?.append(DiagnosticEvent(at: at, kind: .fetch, provider: c.provider, trigger: trigger,
                                                  status: .error, errorCode: error.code))
        return await publish(ProviderState(provider: c.provider, accountId: accountId, status: .error, lastAttemptAt: at,
                                           freshForSeconds: freshForSeconds, error: error, connectionId: c.id), record: nil)
    }

    /// History first (canonical), then cache. Returns the merged state as the UI should show it.
    private func publish(_ state: ProviderState, record: RefreshRecord?) async -> ProviderState {
        if let record { _ = try? await history.record(record) }
        if let merged = try? cache.merge([state], generatedAt: now()), let s = merged.state(key: state.connectionKey) {
            return s
        }
        return state
    }

    // MARK: Connections

    /// Drops a connection that was turned off from the shared cache. Its history stays until the
    /// user deletes it.
    public func remove(_ connection: Connection) async {
        try? await history.deactivate(connectionId: connection.id)
        try? cache.remove(keys: [connection.key], generatedAt: now())
    }

    /// Removes cached states of connections that no longer exist, so the widget never shows them.
    /// Returns true if the cache changed.
    @discardableResult
    public func reconcile(_ known: [Connection]) throws -> Bool {
        guard let envelope = try cache.read() else { return false }
        let keys = Set(known.map(\.key))
        let stale = Set(envelope.providers.map(\.connectionKey)).subtracting(keys)
        guard !stale.isEmpty else { return false }
        try cache.remove(keys: stale, generatedAt: now())
        return true
    }

    /// Republishes history's last good snapshots when the cache is missing or older (a crash between
    /// the history commit and the cache write, or a deleted cache). Only for existing connections.
    public func restoreCacheFromHistory(_ known: [Connection]) async throws {
        let envelope = try? cache.read()
        let active = try await history.activeAccountsByConnection()
        var restore: [ProviderState] = []
        for c in known {
            guard let (provider, accountId) = active[c.id], provider == c.provider,
                  let snap = try await history.latestSnapshot(accountId: accountId) else { continue }
            let cached = envelope?.state(key: c.key)
            if cached?.accountId == accountId, let s = cached?.snapshot, s.fetchedAt >= snap.fetchedAt { continue }
            restore.append(ProviderState(provider: provider, accountId: accountId, status: .ok,
                                         lastAttemptAt: snap.fetchedAt, lastSuccessAt: snap.fetchedAt,
                                         freshForSeconds: freshForSeconds, snapshot: snap, connectionId: c.id))
        }
        if !restore.isEmpty { try cache.merge(restore, generatedAt: now()) }
    }
}
