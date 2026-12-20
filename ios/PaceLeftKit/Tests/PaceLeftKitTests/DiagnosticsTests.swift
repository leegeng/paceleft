import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Diagnostics", .language(.ko))
struct DiagnosticsTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func recordsRefreshOutcomesWithoutAccountsOrValues() async throws {
        let dir = tempDirectory()
        let log = DiagnosticsLog.inDirectory(dir)
        let clock = TestClock(t0)
        let c = RefreshCoordinator(history: HistoryStore(modelContainer: try HistorySchema.inMemoryContainer()),
                                   cache: SnapshotCache(directory: dir), diagnostics: log, now: { clock.now })
        let sync = CompanionSyncTests()
        let source = FakeCompanionSource()
        let mac = MacSource(deviceId: sync.mini.deviceId, deviceName: "Private Mac Name",
                            account: MacAccount(id: "abc123", label: "jo***@x.example"))
        source.set(sync.payload(.claude, at: t0, used: 37, from: mac))
        let connection = Connection(provider: .claude, source: mac)

        _ = await c.refresh(from: source, connections: [connection], trigger: .launch)
        source.fail(.unavailable)
        clock.advance(60)
        _ = await c.refresh(from: source, connections: [connection], trigger: .poll)
        source.fail(nil)
        source.removeAll(of: mac)
        clock.advance(60)
        _ = await c.refresh(from: source, connections: [connection], trigger: .poll)
        await log.append(DiagnosticEvent(at: clock.now, kind: .backgroundTask))

        let summary = DiagnosticsSummary.make(await log.events(), now: clock.now)
        let counts = try #require(summary.providers[.claude])
        #expect(counts.attempts == 3 && counts.ok == 1 && counts.network == 1 && counts.stopped == 1)
        #expect(counts.byTrigger == [.launch: 1, .poll: 2] && summary.backgroundRuns == 1)
        #expect(summary.report().contains("Claude: iCloud 읽기 3 / 성공 1 (오래된 값 0)"))

        let raw = String(decoding: try Data(contentsOf: log.fileURL), as: UTF8.self)
        for text in [raw, summary.report()] {
            for hidden in ["Private Mac Name", "abc123", "x.example", "37"] { #expect(!text.contains(hidden)) }
        }
    }

    /// The Mac stopped getting new values but its last one is still in iCloud: reads work, and the
    /// report says they only found an old value.
    @Test func countsReadsThatOnlyFoundAnOldValue() async throws {
        let dir = tempDirectory()
        let log = DiagnosticsLog.inDirectory(dir)
        let clock = TestClock(t0)
        let c = RefreshCoordinator(history: HistoryStore(modelContainer: try HistorySchema.inMemoryContainer()),
                                   cache: SnapshotCache(directory: dir), diagnostics: log, now: { clock.now })
        let sync = CompanionSyncTests()
        let source = FakeCompanionSource()
        source.set(sync.payload(.grok, at: t0, used: 43, from: sync.mini))
        let connection = Connection(provider: .grok, source: sync.mini)
        _ = await c.refresh(from: source, connections: [connection])
        clock.advance(13 * 3600)
        _ = await c.refresh(from: source, connections: [connection])

        let summary = DiagnosticsSummary.make(await log.events(), now: clock.now)
        let counts = try #require(summary.providers[.grok])
        #expect(counts.attempts == 2 && counts.ok == 2 && counts.old == 1)
        #expect(summary.report().contains("성공 2 (오래된 값 1)"))
    }

    /// Events saved before `oldValue` existed still load.
    @Test func readsEventsFromOlderVersions() async throws {
        let log = DiagnosticsLog.inDirectory(tempDirectory())
        try FileManager.default.createDirectory(at: log.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"at":"2026-12-19T19:53:01Z","kind":"fetch","provider":"grok","status":"ok","trigger":"manual"}]"#.utf8)
            .write(to: log.fileURL)
        let events = await log.events()
        #expect(events.count == 1 && events.first?.oldValue == nil)
    }

    @Test func summaryWindowAndBackgroundGaps() {
        let hours: [Double] = [-50, -10, -7, -1] // the first is outside 48 hours
        let events = hours.map { DiagnosticEvent(at: t0.addingTimeInterval($0 * 3600), kind: .backgroundTask) }
            + [DiagnosticEvent(at: t0.addingTimeInterval(-3600), kind: .backgroundExpired)]
        let s = DiagnosticsSummary.make(events, now: t0)
        #expect(s.backgroundRuns == 3 && s.backgroundExpired == 1)
        #expect(abs((s.longestBackgroundGap ?? 0) - 6 * 3600) < 0.001)
    }

    @Test func ringBufferIsBounded() async {
        let log = DiagnosticsLog.inDirectory(tempDirectory())
        for i in 0..<(DiagnosticsLog.maxEvents + 5) {
            await log.append(DiagnosticEvent(at: t0.addingTimeInterval(Double(i)), kind: .backgroundTask))
        }
        let all = await log.events()
        #expect(all.count == DiagnosticsLog.maxEvents && all.first?.at == t0.addingTimeInterval(5))
    }
}
