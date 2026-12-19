import Foundation
import Testing
@testable import PaceLeftKit

func makeSnapshot(_ provider: Provider = .codex, account: String = "codex-1", fetchedAt: Date,
                  used: Double = 30, reset: Date? = nil, id: UUID = UUID()) -> UsageSnapshot {
    UsageSnapshot(id: id, provider: provider, accountId: account, plan: "Plus", source: .companion, fetchedAt: fetchedAt, windows: [
        UsageWindow(id: "\(provider.rawValue).short.all", label: "5-hour", kind: .shortTerm, scope: "all",
                    durationSeconds: 18_000, usedPercent: used, remainingPercent: 100 - used,
                    resetsAt: reset ?? fetchedAt.addingTimeInterval(3600), isPrimary: true),
    ])
}

@Suite("Snapshot cache and freshness")
struct CacheAndFreshnessTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func tempCache() -> SnapshotCache {
        SnapshotCache(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("paceleft-tests-\(UUID().uuidString)"))
    }

    @Test func roundTripPreservesValues() throws {
        let cache = tempCache()
        let snap = makeSnapshot(fetchedAt: t0.addingTimeInterval(0.123))
        let state = ProviderState(provider: .codex, accountId: "codex-1", status: .ok,
                                  lastAttemptAt: snap.fetchedAt, lastSuccessAt: snap.fetchedAt, snapshot: snap)
        try cache.merge([state], generatedAt: t0)
        let read = try #require(try cache.read())
        #expect(read.schemaVersion == 2)
        #expect(read.state(for: .codex)?.snapshot == snap)
    }

    @Test func failureKeepsLastGoodSnapshot() throws {
        let cache = tempCache()
        let good = makeSnapshot(fetchedAt: t0)
        try cache.merge([ProviderState(provider: .codex, accountId: "codex-1", status: .ok,
                                       lastAttemptAt: t0, snapshot: good)], generatedAt: t0)
        let failed = ProviderState(provider: .codex, accountId: "codex-1", status: .error,
                                   lastAttemptAt: t0.addingTimeInterval(300), snapshot: nil, error: SafeError(code: .network))
        let merged = try cache.merge([failed], generatedAt: t0.addingTimeInterval(300))
        let s = try #require(merged.state(for: .codex))
        #expect(s.status == .error && s.snapshot == good && s.lastSuccessAt == t0)
    }

    @Test func olderResultNeverOverwritesNewer() {
        let newer = makeSnapshot(fetchedAt: t0.addingTimeInterval(600), used: 50)
        let older = makeSnapshot(fetchedAt: t0, used: 10)
        let existing = SnapshotEnvelope(generatedAt: t0.addingTimeInterval(600), providers: [
            ProviderState(provider: .codex, accountId: "codex-1", status: .ok,
                          lastAttemptAt: t0.addingTimeInterval(600), snapshot: newer)])
        let merged = SnapshotCache.merge(existing: existing, incoming: [
            ProviderState(provider: .codex, accountId: "codex-1", status: .ok, lastAttemptAt: t0, snapshot: older),
        ], generatedAt: t0)
        #expect(merged.state(for: .codex)?.snapshot?.usedPercentShort == 50)
        #expect(merged.generatedAt == t0.addingTimeInterval(600))
    }

    @Test func accountChangeDropsPreviousValues() {
        let existing = SnapshotEnvelope(generatedAt: t0, providers: [
            ProviderState(provider: .codex, accountId: "old", status: .ok, snapshot: makeSnapshot(account: "old", fetchedAt: t0))])
        let merged = SnapshotCache.merge(existing: existing, incoming: [
            ProviderState(provider: .codex, accountId: "new", status: .error, lastAttemptAt: t0, error: SafeError(code: .network)),
        ], generatedAt: t0)
        #expect(merged.state(for: .codex)?.snapshot == nil)
    }

    @Test func otherProvidersUntouched() throws {
        let cache = tempCache()
        try cache.merge([ProviderState(provider: .claude, accountId: "claude-1", status: .ok,
                                       snapshot: makeSnapshot(.claude, account: "claude-1", fetchedAt: t0))], generatedAt: t0)
        try cache.merge([ProviderState(provider: .grok, accountId: "grok-1", status: .error,
                                       error: SafeError(code: .iCloudAccount))], generatedAt: t0)
        let read = try #require(try cache.read())
        #expect(read.providers.map(\.provider) == [.claude, .grok])
        #expect(read.state(for: .claude)?.snapshot != nil)
    }

    @Test func corruptFileIsQuarantinedAndUnsupportedSchemaIsReported() throws {
        let cache = tempCache()
        try FileManager.default.createDirectory(at: cache.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{garbage".utf8).write(to: cache.fileURL)
        #expect(try cache.read() == nil)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: cache.fileURL.deletingLastPathComponent().path)
        #expect(siblings.contains { $0.hasPrefix("snapshot-v2.corrupt-") })

        try Data(#"{"schemaVersion":3,"generatedAt":"2026-12-12T00:00:00Z","providers":[]}"#.utf8).write(to: cache.fileURL)
        #expect(throws: SnapshotCacheError.unsupportedSchema(3)) { try cache.read() }
        // A newer schema is preserved, never overwritten by an older app.
        #expect(throws: SnapshotCacheError.unsupportedSchema(3)) { try cache.merge([], generatedAt: t0) }
    }

    // MARK: Freshness

    @Test func freshnessRules() {
        let snap = makeSnapshot(fetchedAt: t0, reset: t0.addingTimeInterval(3600))
        var state = ProviderState(provider: .codex, accountId: "codex-1", status: .ok, freshForSeconds: 900, snapshot: snap)
        #expect(FreshnessEvaluator.evaluate(state, now: t0.addingTimeInterval(600)).level == .fresh)
        #expect(FreshnessEvaluator.evaluate(state, now: t0.addingTimeInterval(901)).level == .stale)

        // Reset passed without a new observation: stale + reset pending, value unchanged.
        let overdue = FreshnessEvaluator.evaluate(
            ProviderState(provider: .codex, accountId: "a", status: .ok, freshForSeconds: 99_999, snapshot: snap),
            now: t0.addingTimeInterval(3601))
        #expect(overdue.level == .stale && overdue.windows.first?.resetPending == true)

        state.status = .error
        #expect(FreshnessEvaluator.evaluate(state, now: t0.addingTimeInterval(60)).level == .stale)

        let skewed = FreshnessEvaluator.evaluate(
            ProviderState(provider: .codex, accountId: "a", status: .ok, snapshot: snap), now: t0.addingTimeInterval(-600))
        #expect(skewed.clockSkew && skewed.level == .stale)

        #expect(FreshnessEvaluator.evaluate(
            ProviderState(provider: .codex, accountId: "a", status: .error), now: t0).level == .unavailable)
    }
}

extension UsageSnapshot {
    var usedPercentShort: Double? { primary(.shortTerm)?.usedPercent }
}
