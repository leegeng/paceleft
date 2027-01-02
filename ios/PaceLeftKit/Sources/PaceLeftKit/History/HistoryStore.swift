import Foundation
import SwiftData

/// Outcome of one refresh attempt, as written to history.
public struct RefreshRecord: Sendable {
    public let observationId: UUID
    public let accountId: String
    public let provider: Provider
    public let attemptedAt: Date
    public let status: FetchStatus
    public let errorCode: ErrorCode?
    /// Present only for a successful observation.
    public let snapshot: UsageSnapshot?

    public init(observationId: UUID, accountId: String, provider: Provider, attemptedAt: Date,
                status: FetchStatus, errorCode: ErrorCode? = nil, snapshot: UsageSnapshot? = nil) {
        self.observationId = observationId
        self.accountId = accountId
        self.provider = provider
        self.attemptedAt = attemptedAt
        self.status = status
        self.errorCode = errorCode
        self.snapshot = snapshot
    }
}

public struct RecordResult: Sendable, Equatable {
    /// false when this observationId was already recorded (idempotent retry).
    public let inserted: Bool
    public let observationsWritten: Int
}

/// Single writer for canonical history. Owned by the app process (foreground + BG task).
@ModelActor
public actor HistoryStore {
    public static let defaultRetentionDays = 365
    public static let failedEventRetentionDays = 30

    // MARK: Accounts

    /// History account for a connection, created on first use.
    public func resolveAccount(provider: Provider, connectionId: String, now: Date) throws -> String {
        let p = provider.rawValue
        let accounts = try modelContext.fetch(FetchDescriptor<AccountEntity>(predicate: #Predicate { $0.provider == p }))
        if let current = accounts.first(where: { $0.isActive && $0.connectionId == connectionId }) { return current.id }
        let account = AccountEntity(provider: p, alias: "\(p)-\(accounts.count + 1)", createdAt: now, connectionId: connectionId)
        modelContext.insert(account)
        try modelContext.save()
        return account.id
    }

    /// Unbinds a connection that was turned off. Its history stays.
    public func deactivate(connectionId: String) throws {
        for a in try modelContext.fetch(FetchDescriptor<AccountEntity>(predicate: #Predicate { $0.isActive }))
        where a.connectionId == connectionId {
            a.isActive = false
        }
        try modelContext.save()
    }

    /// Moves the history of `from` under the account of `into`, and returns that account's id. Saved in
    /// batches: a run cut short leaves the rest in place, and running it again moves only the rest.
    public func mergeConnections(provider: Provider, from: [String], into: String, now: Date) throws -> String {
        let target = try resolveAccount(provider: provider, connectionId: into, now: now)
        let p = provider.rawValue
        do {
            let accounts = try modelContext.fetch(FetchDescriptor<AccountEntity>(predicate: #Predicate { $0.provider == p }))
            let kept = accounts.first { $0.id == target }
            for account in accounts where from.contains(account.connectionId) && account.id != target {
                let old = account.id
                var events = FetchDescriptor<RefreshEventEntity>(predicate: #Predicate { $0.accountId == old })
                events.fetchLimit = Self.batchSize
                while case let batch = try modelContext.fetch(events), !batch.isEmpty {
                    for e in batch { e.accountId = target }
                    try modelContext.save()
                }
                var observations = FetchDescriptor<QuotaObservationEntity>(predicate: #Predicate { $0.accountId == old })
                observations.fetchLimit = Self.batchSize
                while case let batch = try modelContext.fetch(observations), !batch.isEmpty {
                    for o in batch { o.accountId = target }
                    try modelContext.save()
                }
                if let kept, kept.plan == nil { kept.plan = account.plan }
                account.isActive = false
            }
            try renumberDefinitions(accountId: target)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        return target
    }

    private static let batchSize = 500

    /// Definition versions count up along an account's own timeline, so two joined timelines need
    /// counting again.
    private func renumberDefinitions(accountId: String) throws {
        var last: [String: (version: Int, fingerprint: String)] = [:]
        var d = FetchDescriptor<QuotaObservationEntity>(predicate: #Predicate { $0.accountId == accountId },
                                                        sortBy: [SortDescriptor(\.observedAt), SortDescriptor(\.key)])
        d.fetchLimit = Self.batchSize
        var offset = 0
        while true {
            d.fetchOffset = offset
            let batch = try modelContext.fetch(d)
            guard !batch.isEmpty else { return }
            for o in batch {
                let version = last[o.metricId].map { $0.fingerprint == o.definitionFingerprint ? $0.version : $0.version + 1 }
                    ?? o.quotaDefinitionVersion
                if o.quotaDefinitionVersion != version { o.quotaDefinitionVersion = version }
                last[o.metricId] = (version, o.definitionFingerprint)
            }
            try modelContext.save()
            offset += batch.count
        }
    }

    /// Active account id per connection id.
    public func activeAccountsByConnection() throws -> [String: (provider: Provider, accountId: String)] {
        var out: [String: (provider: Provider, accountId: String)] = [:]
        for a in try modelContext.fetch(FetchDescriptor<AccountEntity>(predicate: #Predicate { $0.isActive })) {
            if let p = Provider(rawValue: a.provider) { out[a.connectionId] = (p, a.id) }
        }
        return out
    }

    public func accountAlias(_ accountId: String) throws -> String? {
        try modelContext.fetch(FetchDescriptor<AccountEntity>(predicate: #Predicate { $0.id == accountId })).first?.alias
    }

    // MARK: Recording

    /// Records one attempt in a single transaction. Failures write only an event row.
    /// Successful observations write one row per valid window; values are copied as observed.
    @discardableResult
    public func record(_ r: RefreshRecord) throws -> RecordResult {
        let oid = r.observationId
        let existing = try modelContext.fetchCount(FetchDescriptor<RefreshEventEntity>(predicate: #Predicate { $0.id == oid }))
        guard existing == 0 else { return RecordResult(inserted: false, observationsWritten: 0) }

        let snapshot = (r.status == .ok) ? r.snapshot : nil
        modelContext.insert(RefreshEventEntity(
            id: oid, accountId: r.accountId, provider: r.provider.rawValue, attemptedAt: r.attemptedAt,
            observedAt: snapshot?.fetchedAt, status: r.status.rawValue, errorCode: r.errorCode?.rawValue,
            source: (snapshot?.source ?? .companion).rawValue))

        var written = 0
        if let snapshot {
            let accountId = r.accountId
            if let plan = snapshot.plan,
               let account = try modelContext.fetch(FetchDescriptor<AccountEntity>(
                   predicate: #Predicate { $0.id == accountId })).first {
                account.plan = plan
            }
            for (position, window) in snapshot.windows.enumerated() where Self.isValid(window) {
                let last = try lastObservation(accountId: r.accountId, metricId: window.id)
                // Same provider-stated measurement seen again: not a new observation.
                if let su = snapshot.sourceUpdatedAt, let last, last.sourceUpdatedAt == su { continue }
                let fingerprint = Self.fingerprint(window, plan: snapshot.plan)
                let version: Int = switch last {
                case nil: 1
                case let l? where l.definitionFingerprint == fingerprint: l.quotaDefinitionVersion
                case let l?: l.quotaDefinitionVersion + 1
                }
                modelContext.insert(QuotaObservationEntity(
                    observationId: oid, accountId: r.accountId, provider: r.provider.rawValue, window: window, position: position,
                    plan: snapshot.plan, observedAt: snapshot.fetchedAt, sourceUpdatedAt: snapshot.sourceUpdatedAt,
                    version: version, fingerprint: fingerprint))
                written += 1
            }
        }
        try modelContext.save()
        return RecordResult(inserted: true, observationsWritten: written)
    }

    static func isValid(_ w: UsageWindow) -> Bool {
        guard let used = w.usedPercent else { return false }
        return used.isFinite && (0...100).contains(used)
    }

    static func fingerprint(_ w: UsageWindow, plan: String?) -> String {
        "\(w.kind.rawValue)|\(w.scope)|\(w.durationSeconds.map(String.init) ?? "-")|\(plan ?? "-")|\(w.isDetail)"
    }

    private func lastObservation(accountId: String, metricId: String) throws -> QuotaObservationEntity? {
        var d = FetchDescriptor<QuotaObservationEntity>(
            predicate: #Predicate { $0.accountId == accountId && $0.metricId == metricId },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        d.fetchLimit = 1
        // Pending inserts in this context are included in fetches.
        return try modelContext.fetch(d).first
    }

    // MARK: Queries

    public func observations(accountId: String, metricId: String? = nil, since: Date? = nil) throws -> [QuotaObservation] {
        let start = since ?? .distantPast
        let d: FetchDescriptor<QuotaObservationEntity>
        if let metricId {
            d = FetchDescriptor(predicate: #Predicate {
                $0.accountId == accountId && $0.metricId == metricId && $0.observedAt >= start
            }, sortBy: [SortDescriptor(\.observedAt)])
        } else {
            d = FetchDescriptor(predicate: #Predicate { $0.accountId == accountId && $0.observedAt >= start },
                                sortBy: [SortDescriptor(\.observedAt)])
        }
        return try modelContext.fetch(d).map(QuotaObservation.init)
    }

    public func eventCount(accountId: String? = nil) throws -> Int {
        if let accountId {
            return try modelContext.fetchCount(FetchDescriptor<RefreshEventEntity>(predicate: #Predicate { $0.accountId == accountId }))
        }
        return try modelContext.fetchCount(FetchDescriptor<RefreshEventEntity>())
    }

    /// Rebuilds the last successful snapshot of an account (cache recovery when the cache is older
    /// than history or was deleted).
    public func latestSnapshot(accountId: String) throws -> UsageSnapshot? {
        let ok = FetchStatus.ok.rawValue
        var d = FetchDescriptor<RefreshEventEntity>(
            predicate: #Predicate { $0.accountId == accountId && $0.status == ok },
            sortBy: [SortDescriptor(\.attemptedAt, order: .reverse)])
        d.fetchLimit = 1
        guard let event = try modelContext.fetch(d).first, let observedAt = event.observedAt,
              let provider = Provider(rawValue: event.provider) else { return nil }
        let oid = event.id
        let rows = try modelContext.fetch(FetchDescriptor<QuotaObservationEntity>(
            predicate: #Predicate { $0.observationId == oid }, sortBy: [SortDescriptor(\.position)]))
        guard !rows.isEmpty else { return nil }
        let windows = rows.compactMap { e -> UsageWindow? in
            guard let kind = WindowKind(rawValue: e.kind) else { return nil }
            return UsageWindow(id: e.metricId, label: e.label, kind: kind, scope: e.scope,
                               durationSeconds: e.windowDurationSeconds, usedPercent: e.usedPercent,
                               remainingPercent: e.remainingPercent, resetsAt: e.resetAt,
                               isPrimary: e.isPrimary, isDetail: e.isDetail)
        }
        return UsageSnapshot(id: oid, provider: provider, accountId: accountId, plan: rows.first?.plan,
                             source: DataSource(rawValue: event.source) ?? .companion, fetchedAt: observedAt,
                             sourceUpdatedAt: rows.first?.sourceUpdatedAt, windows: windows)
    }

    // MARK: Retention and deletion

    /// Drops observations older than `retentionDays` and failed events older than 30 days.
    @discardableResult
    public func prune(now: Date, retentionDays: Int = HistoryStore.defaultRetentionDays) throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        let failedCutoff = now.addingTimeInterval(-Double(Self.failedEventRetentionDays) * 86_400)
        let ok = FetchStatus.ok.rawValue
        let oldObs = try modelContext.fetch(FetchDescriptor<QuotaObservationEntity>(predicate: #Predicate { $0.observedAt < cutoff }))
        let oldEvents = try modelContext.fetch(FetchDescriptor<RefreshEventEntity>(predicate: #Predicate {
            $0.attemptedAt < cutoff || ($0.status != ok && $0.attemptedAt < failedCutoff)
        }))
        for o in oldObs { modelContext.delete(o) }
        for e in oldEvents { modelContext.delete(e) }
        try modelContext.save()
        return oldObs.count + oldEvents.count
    }

    /// "Delete history" — separate from turning an account off.
    public func deleteHistory(provider: Provider? = nil) throws {
        if let provider {
            let p = provider.rawValue
            try modelContext.delete(model: QuotaObservationEntity.self, where: #Predicate { $0.provider == p })
            try modelContext.delete(model: RefreshEventEntity.self, where: #Predicate { $0.provider == p })
            try modelContext.delete(model: AccountEntity.self, where: #Predicate { $0.provider == p })
        } else {
            try modelContext.delete(model: QuotaObservationEntity.self)
            try modelContext.delete(model: RefreshEventEntity.self)
            try modelContext.delete(model: AccountEntity.self)
        }
        try modelContext.save()
    }
}
