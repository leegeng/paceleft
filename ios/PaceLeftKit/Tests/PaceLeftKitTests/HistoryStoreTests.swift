import Foundation
import SwiftData
import Testing
@testable import PaceLeftKit

@Suite("History store (SwiftData, in-memory)")
struct HistoryStoreTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func store() throws -> HistoryStore { HistoryStore(modelContainer: try HistorySchema.inMemoryContainer()) }

    func success(_ account: String, at: Date, used: Double, plan: String? = "Plus", sourceUpdatedAt: Date? = nil,
                 duration: Int = 18_000, id: UUID = UUID()) -> RefreshRecord {
        var snap = makeSnapshot(.codex, account: account, fetchedAt: at, used: used, id: id)
        snap.plan = plan
        snap.sourceUpdatedAt = sourceUpdatedAt
        snap.windows[0].durationSeconds = duration
        return RefreshRecord(observationId: id, accountId: account, provider: .codex, attemptedAt: at, status: .ok, snapshot: snap)
    }

    @Test func eachConnectionKeepsItsOwnAccount() async throws {
        let h = try store()
        let a = try await h.resolveAccount(provider: .codex, connectionId: "a", now: t0)
        #expect(try await h.resolveAccount(provider: .codex, connectionId: "a", now: t0) == a)
        let b = try await h.resolveAccount(provider: .codex, connectionId: "b", now: t0)
        #expect(a != b)
        #expect(try await h.accountAlias(a) == "codex-1")
        #expect(try await h.accountAlias(b) == "codex-2")
        try await h.deactivate(connectionId: "a")
        #expect(try await h.activeAccountsByConnection().keys.sorted() == ["b"])
    }

    @Test func idempotentByObservationId() async throws {
        let h = try store()
        let acct = try await h.resolveAccount(provider: .codex, connectionId: "c", now: t0)
        let rec = success(acct, at: t0, used: 10)
        #expect(try await h.record(rec) == RecordResult(inserted: true, observationsWritten: 1))
        #expect(try await h.record(rec) == RecordResult(inserted: false, observationsWritten: 0))
        #expect(try await h.observations(accountId: acct).count == 1)
    }

    @Test func identicalValuesFromIndependentFetchesAreKept() async throws {
        let h = try store()
        let acct = try await h.resolveAccount(provider: .codex, connectionId: "c", now: t0)
        try await h.record(success(acct, at: t0, used: 10))
        try await h.record(success(acct, at: t0.addingTimeInterval(1800), used: 10))
        #expect(try await h.observations(accountId: acct, metricId: "codex.short.all").count == 2)
    }

    @Test func sameSourceMeasurementIsNotDuplicated() async throws {
        let h = try store()
        let acct = try await h.resolveAccount(provider: .claude, connectionId: "c", now: t0)
        try await h.record(success(acct, at: t0, used: 10, sourceUpdatedAt: t0))
        let again = try await h.record(success(acct, at: t0.addingTimeInterval(600), used: 10, sourceUpdatedAt: t0))
        #expect(again.inserted && again.observationsWritten == 0)
        #expect(try await h.observations(accountId: acct).count == 1)
    }

    @Test func failuresWriteEventsOnly() async throws {
        let h = try store()
        let acct = try await h.resolveAccount(provider: .codex, connectionId: "c", now: t0)
        // A failure carrying a stale snapshot must not duplicate it as a new measurement.
        let r = RefreshRecord(observationId: UUID(), accountId: acct, provider: .codex, attemptedAt: t0,
                              status: .error, errorCode: .network, snapshot: makeSnapshot(account: acct, fetchedAt: t0))
        #expect(try await h.record(r).observationsWritten == 0)
        #expect(try await h.eventCount(accountId: acct) == 1)
        #expect(try await h.observations(accountId: acct).isEmpty)
        #expect(try await h.latestSnapshot(accountId: acct) == nil)
    }

    @Test func definitionVersionBumpsOnPlanOrDurationChange() async throws {
        let h = try store()
        let acct = try await h.resolveAccount(provider: .codex, connectionId: "c", now: t0)
        try await h.record(success(acct, at: t0, used: 10, plan: "Plus"))
        try await h.record(success(acct, at: t0.addingTimeInterval(60), used: 11, plan: "Plus"))
        try await h.record(success(acct, at: t0.addingTimeInterval(120), used: 5, plan: "Pro"))
        try await h.record(success(acct, at: t0.addingTimeInterval(180), used: 6, plan: "Pro", duration: 7200))
        let versions = try await h.observations(accountId: acct).map(\.quotaDefinitionVersion)
        #expect(versions == [1, 1, 2, 3])
    }

    @Test func latestSnapshotRebuildsCacheState() async throws {
        let h = try store()
        let acct = try await h.resolveAccount(provider: .codex, connectionId: "c", now: t0)
        let id = UUID()
        let rec = success(acct, at: t0.addingTimeInterval(300), used: 42, id: id)
        try await h.record(success(acct, at: t0, used: 10))
        try await h.record(rec)
        try await h.record(RefreshRecord(observationId: UUID(), accountId: acct, provider: .codex,
                                         attemptedAt: t0.addingTimeInterval(600), status: .error, errorCode: .network))
        let rebuilt = try #require(try await h.latestSnapshot(accountId: acct))
        #expect(rebuilt == rec.snapshot)
    }

    @Test func retention() async throws {
        let h = try store()
        let acct = try await h.resolveAccount(provider: .codex, connectionId: "c", now: t0)
        try await h.record(success(acct, at: t0, used: 10))
        try await h.record(RefreshRecord(observationId: UUID(), accountId: acct, provider: .codex,
                                         attemptedAt: t0, status: .error, errorCode: .network))
        let now = t0.addingTimeInterval(40 * 86_400)
        try await h.record(success(acct, at: now, used: 20))
        // 40 days later: failed event (30-day retention) is gone, observations stay.
        #expect(try await h.prune(now: now) == 1)
        #expect(try await h.observations(accountId: acct).count == 2)
        // 366 days later: the first observation and its event are gone.
        #expect(try await h.prune(now: t0.addingTimeInterval(366 * 86_400)) == 2)
        #expect(try await h.observations(accountId: acct).map(\.usedPercent) == [20])
    }

    @Test func deleteHistoryPerProvider() async throws {
        let h = try store()
        let c = try await h.resolveAccount(provider: .codex, connectionId: "c", now: t0)
        let k = try await h.resolveAccount(provider: .grok, connectionId: "c", now: t0)
        try await h.record(success(c, at: t0, used: 10))
        var grok = success(k, at: t0, used: 30)
        grok = RefreshRecord(observationId: grok.observationId, accountId: k, provider: .grok, attemptedAt: t0,
                             status: .ok, snapshot: grok.snapshot)
        try await h.record(grok)
        try await h.deleteHistory(provider: .codex)
        #expect(try await h.observations(accountId: c).isEmpty)
        #expect(try await h.observations(accountId: k).count == 1)
    }
}
