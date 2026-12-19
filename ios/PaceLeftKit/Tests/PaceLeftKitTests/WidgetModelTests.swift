import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Widget content, timeline and deep links", .language(.ko))
struct WidgetModelTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func window(_ id: String, _ kind: WindowKind, used: Double, reset: TimeInterval, detail: Bool = false) -> UsageWindow {
        UsageWindow(id: id, label: kind == .shortTerm ? "5-hour" : "Weekly", kind: kind, scope: "all",
                    durationSeconds: kind == .shortTerm ? 18_000 : 604_800, usedPercent: used,
                    remainingPercent: 100 - used, resetsAt: now.addingTimeInterval(reset), isPrimary: !detail, isDetail: detail)
    }

    func state(_ p: Provider, status: FetchStatus = .ok, windows: [UsageWindow], fetchedAgo: TimeInterval = 60) -> ProviderState {
        let snap = windows.isEmpty ? nil : UsageSnapshot(provider: p, accountId: "a", plan: nil, source: .companion,
                                                         fetchedAt: now.addingTimeInterval(-fetchedAgo), windows: windows)
        return ProviderState(provider: p, accountId: "a", status: status, lastSuccessAt: snap?.fetchedAt,
                             freshForSeconds: 900, snapshot: snap)
    }

    @Test func summariesUseLongTermHeadlineAndFixedOrder() {
        let env = SnapshotEnvelope(generatedAt: now, providers: [
            state(.grok, windows: [window("grok.short.all", .shortTerm, used: 30, reset: 3600)]),
            state(.claude, windows: [window("claude.short.all", .shortTerm, used: 10, reset: 3600),
                                     window("claude.weekly.all", .weekly, used: 60, reset: 86_400)]),
        ])
        let s = WidgetContent.summaries(env, now: now)
        #expect(s.map(\.provider) == [.claude, .grok])
        #expect(s[0].headline?.id == "claude.weekly.all" && s[0].headlineLabel == "주간")
        #expect(s[1].headline?.id == "grok.short.all" && s[1].headlineLabel == "5시간") // fallback keeps real label
        #expect(s[0].status == nil && s[0].freshness == .fresh)
    }

    @Test func failedProviderWithoutDataShowsDashNotZero() {
        let env = SnapshotEnvelope(generatedAt: now, providers: [state(.grok, status: .error, windows: [])])
        let s = WidgetContent.summaries(env, now: now)[0]
        #expect(s.headline == nil && s.status == "오류")
        #expect(UsagePresentation.remainingText(s.headline) == "—")
    }

    @Test func staleAndResetPendingAtLaterEntry() {
        let env = SnapshotEnvelope(generatedAt: now, providers: [
            state(.codex, windows: [window("codex.weekly.all", .weekly, used: 50, reset: 600)]),
        ])
        let later = WidgetContent.summaries(env, now: now.addingTimeInterval(1200))[0]
        #expect(later.freshness == .stale && later.status == "오래됨" && later.resetPending)
        #expect(later.headline?.remainingPercent == 50) // value unchanged until a new observation
    }

    @Test func timelineHasStaleAndResetEntries() {
        let env = SnapshotEnvelope(generatedAt: now, providers: [
            state(.codex, windows: [window("codex.short.all", .shortTerm, used: 50, reset: 600)], fetchedAgo: 60),
        ])
        let dates = WidgetTimelinePlanner.entryDates(env, now: now)
        #expect(dates.first == now)
        #expect(dates.contains(now.addingTimeInterval(601)))          // reset passes
        #expect(dates.contains(now.addingTimeInterval(-60 + 900 + 1))) // turns stale
        #expect(dates == dates.sorted() && dates.count <= WidgetTimelinePlanner.maxEntries)
        #expect(dates.allSatisfy { $0 <= now.addingTimeInterval(WidgetTimelinePlanner.horizon) })
        #expect(WidgetTimelinePlanner.entryDates(nil, now: now).first == now)
    }

    @Test(arguments: [
        ("paceleft://dashboard", DeepLink.dashboard),
        ("paceleft://provider/codex", DeepLink.provider(.codex)),
        ("paceleft://provider/CLAUDE", DeepLink.provider(.claude)),
        ("paceleft://provider/unknown", DeepLink.dashboard),
        ("paceleft://provider/codex/extra", DeepLink.dashboard),
        ("https://evil.example/provider/codex", DeepLink.dashboard),
        ("paceleft://settings", DeepLink.dashboard),
    ])
    func deepLinkAllowlist(raw: String, expected: DeepLink) {
        #expect(DeepLink(url: URL(string: raw)!) == expected)
    }

    @Test func deepLinkRoundTrip() {
        for p in Provider.allCases { #expect(DeepLink(url: DeepLink.provider(p).url) == .provider(p)) }
        #expect(DeepLink(url: DeepLink.dashboard.url) == .dashboard)
    }
}
