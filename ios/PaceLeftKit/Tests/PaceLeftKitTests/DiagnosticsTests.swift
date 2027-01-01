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

    // MARK: Widget timeline

    private func widgetRun(_ hours: Double, _ outcome: WidgetReadOutcome?) -> [DiagnosticEvent] {
        let at = t0.addingTimeInterval(hours * 3600)
        return [DiagnosticEvent(at: at, kind: .widgetTimeline)]
            + (outcome.map { [DiagnosticEvent(at: at.addingTimeInterval(5), kind: .widgetRead, widgetRead: $0)] } ?? [])
    }

    @Test func countsWidgetTimelineRunsAndReadOutcomes() {
        let events = widgetRun(-50, .failed) // outside 48 hours
            + widgetRun(-1, .timedOut) + widgetRun(-10, .succeeded) + widgetRun(-9, .succeeded) + widgetRun(-4, .timedOut)
            + widgetRun(-3, .failed) + widgetRun(-2, .skipped) + widgetRun(-1.5, nil) // ended before its read did
        let s = DiagnosticsSummary.make(events, now: t0)
        #expect(s.widgetTimelineRuns == 7 && s.lastWidgetTimelineRun == t0.addingTimeInterval(-3600))
        #expect(s.longestWidgetTimelineGap == TimeInterval(5 * 3600))
        #expect(s.widgetReads == [.succeeded: 2, .timedOut: 2, .failed: 1, .skipped: 1])
        #expect(s.backgroundRuns == 0 && s.longestBackgroundGap == nil && s.providers.isEmpty)
        #expect(s.report().contains("위젯 타임라인 실행 7회, 마지막 2027-01-15T07:00:00Z, 최대 간격 300분"))
        #expect(s.report().contains("위젯 iCloud 읽기: 성공 2 / 시간 초과 2 / 실패 1 / 건너뜀 1"))
        AppLanguage.$override.withValue(.en) {
            #expect(s.report().contains("Widget timeline runs 7, last 2027-01-15T07:00:00Z, longest gap 300m"))
            #expect(s.report().contains("Widget iCloud reads: ok 2 / timed out 2 / failed 1 / skipped 1"))
        }
    }

    /// The old `widget` count keeps its meaning, and its label says it is the button.
    @Test func refreshButtonIsCountedApartFromTimelineRuns() {
        let tap = DiagnosticEvent(at: t0, kind: .fetch, provider: .codex, trigger: .widget, status: .ok)
        let s = DiagnosticsSummary.make([tap] + widgetRun(-1, .succeeded), now: t0)
        #expect(s.providers[.codex]?.byTrigger == [.widget: 1] && s.widgetTimelineRuns == 1)
        #expect(s.report().contains("[위젯 새로고침 버튼 1]"))
        AppLanguage.$override.withValue(.en) { #expect(s.report().contains("[widget refresh button 1]")) }
    }

    @Test func widgetOnlyAppendsAndTheAppReadsBothLogs() async throws {
        let dir = tempDirectory()
        let log = DiagnosticsLog.inDirectory(dir)
        await log.append(DiagnosticEvent(at: t0, kind: .backgroundTask))
        let appFile = try Data(contentsOf: log.fileURL)

        let widget = WidgetDiagnosticsLog(directory: dir)
        let run = widgetRun(0, .timedOut)
        widget.append(run[0])
        let before = try Data(contentsOf: widget.fileURL(for: t0))
        widget.append(run[1])
        #expect(try Data(contentsOf: widget.fileURL(for: t0)).starts(with: before))
        #expect(try Data(contentsOf: log.fileURL) == appFile)

        // The app keeps its events in memory; its next write must not lose the widget's.
        await log.append(DiagnosticEvent(at: t0, kind: .backgroundExpired))
        #expect(await log.events().map(\.kind) == [.backgroundTask, .backgroundExpired, .widgetTimeline, .widgetRead])
        #expect(await log.events().last?.widgetRead == .timedOut)

        await log.clear()
        #expect(await log.events().isEmpty)
        widget.append(run[0])
        #expect(await log.events().count == 1)
    }

    @Test func concurrentWidgetAppendsKeepEveryEvent() async throws {
        let dir = tempDirectory()
        let log = DiagnosticsLog.inDirectory(dir)
        await log.append(DiagnosticEvent(at: t0, kind: .backgroundTask))
        let t0 = t0
        await withTaskGroup(of: Void.self) { tasks in
            for _ in 0..<20 {
                tasks.addTask {
                    // Each has its own descriptor, as separate processes do.
                    for _ in 0..<25 { WidgetDiagnosticsLog(directory: dir).append(DiagnosticEvent(at: t0, kind: .widgetTimeline)) }
                }
                tasks.addTask { await log.append(DiagnosticEvent(at: t0, kind: .backgroundTask)) }
            }
        }
        let summary = DiagnosticsSummary.make(await DiagnosticsLog.inDirectory(dir).events(), now: t0)
        #expect(summary.widgetTimelineRuns == 500 && summary.backgroundRuns == 21)
    }

    @Test func skipsACutOffWidgetLine() async throws {
        let dir = tempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let widget = WidgetDiagnosticsLog(directory: dir)
        try Data("\n{\"at\":\"2027-01".utf8).write(to: widget.fileURL(for: t0))
        widget.append(DiagnosticEvent(at: t0, kind: .widgetTimeline))
        #expect(await DiagnosticsLog.inDirectory(dir).events() == [DiagnosticEvent(at: t0, kind: .widgetTimeline)])
    }

    @Test func appRemovesOnlyWidgetDaysTooOldToShow() async throws {
        let dir = tempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let widget = WidgetDiagnosticsLog(directory: dir)
        for days in [-20.0, -7, 0] { widget.append(DiagnosticEvent(at: t0.addingTimeInterval(days * 86_400), kind: .widgetTimeline)) }
        let log = DiagnosticsLog.inDirectory(dir)
        #expect(await log.events().count == 3)
        await log.append(DiagnosticEvent(at: t0, kind: .backgroundTask))
        let left = await log.events().filter { $0.kind == .widgetTimeline }.map(\.at)
        #expect(left == [t0.addingTimeInterval(-7 * 86_400), t0])
    }

    @Test func widgetReadReportsHowItEnded() async {
        let sync = CompanionSyncTests()
        let source = FakeCompanionSource()
        source.set(sync.payload(.claude, at: t0))
        let ok = await WidgetMacRead.run(from: source, timeout: .seconds(30))
        #expect(ok.outcome == .succeeded && ok.payloads?.count == 1)

        source.fail(.unavailable)
        let failed = await WidgetMacRead.run(from: source, timeout: .seconds(30))
        #expect(failed.outcome == .failed && failed.payloads == nil)

        let slow = await WidgetMacRead.run(from: SlowSource(), timeout: .milliseconds(20))
        #expect(slow.outcome == .timedOut && slow.payloads == nil)

        let none = await WidgetMacRead.run(from: nil, timeout: .seconds(30))
        #expect(none.outcome == .skipped && none.payloads == nil)

        let cancelled = Task { await WidgetMacRead.run(from: SlowSource(), timeout: .seconds(30)) }
        cancelled.cancel()
        #expect(await cancelled.value.outcome == .failed)
    }
}

/// Never answers; ends only when cancelled.
private struct SlowSource: CompanionSource {
    func fetchAll() async throws(CompanionSyncError) -> [CompanionPayload] {
        try? await Task.sleep(for: .seconds(60))
        throw .unavailable
    }
}
