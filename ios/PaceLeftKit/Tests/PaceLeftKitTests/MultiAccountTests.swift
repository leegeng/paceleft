import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Several accounts per provider", .language(.ko))
struct MultiAccountTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func state(_ c: Connection) -> ProviderState {
        ProviderState(provider: c.provider, accountId: "acc-\(c.id)", status: .ok, lastAttemptAt: t0, connectionId: c.id)
    }

    @Test func storeKeepsOrderAndCleansAliases() throws {
        let store = ConnectionStore(directory: tempDirectory())
        #expect(store.readIfPresent() == nil)
        let grok = Connection.test(.grok), home = Connection.test(.claude, alias: "Home", createdAt: t0)
        let work = Connection.test(.claude, alias: "  회사\n팀  ", createdAt: t0.addingTimeInterval(10))
        for c in [grok, work, home] { try store.upsert(c) }
        #expect(store.all() == [home, work, grok])
        #expect(work.alias == "회사 팀" && work.displayName == "Claude · 회사 팀")
        #expect(Connection.cleanAlias("   ") == nil)
        #expect(Connection.cleanAlias(String(repeating: "가", count: 40))?.count == Connection.maxAliasLength)
        try store.remove(key: grok.key)
        #expect(store.all() == [home, work])
    }

    @Test func widgetShowsVisibleConnectionsWithAliases() {
        let work = Connection.test(.claude, alias: "회사", createdAt: t0)
        let hidden = Connection.test(.claude, alias: "개인", createdAt: t0.addingTimeInterval(1), showInWidget: false)
        let removed = Connection.test(.claude), codex = Connection.test(.codex)
        let env = SnapshotEnvelope(generatedAt: t0, providers: [work, hidden, removed, codex].map(state))
        let rows = WidgetContent.summaries(env, connections: [work, hidden, codex], now: t0)
        #expect(rows.map(\.title) == ["Claude · 회사", "Codex"])
        #expect(rows.map(\.key) == [work.key, codex.key])
        // Without a connection list every cached state is shown.
        #expect(WidgetContent.summaries(env, now: t0).count == 4)
    }

    @Test func widgetSelectionOverridesShowInWidget() {
        let home = Connection.test(.claude), work = Connection.test(.claude, alias: "회사", createdAt: t0, showInWidget: false)
        let codexWork = Connection.test(.codex, alias: "회사"), gone = Connection.test(.grok)
        let connections = [home, work, codexWork]
        let env = SnapshotEnvelope(generatedAt: t0, providers: [home, work, codexWork, gone].map(state))
        func titles(_ keys: [String]) -> [String] {
            WidgetContent.summaries(env, connections: connections, selectedKeys: keys, now: t0).map(\.title)
        }
        // Picked order is kept, hidden-in-app accounts can be picked, removed/duplicate keys are skipped.
        #expect(titles([codexWork.key, work.key, gone.key, work.key]) == ["Codex · 회사", "Claude · 회사"])
        // An empty choice falls back to the app setting; only removed accounts shows nothing.
        #expect(titles([]) == ["Claude", "Codex · 회사"])
        #expect(titles([gone.key]).isEmpty)
    }

    @Test func accountDeepLinks() {
        let id = UUID().uuidString
        #expect(DeepLink(url: URL(string: "paceleft://account/claude/\(id)")!) == .connection(.claude, id))
        for bad in ["claude/primary", "claude/../../etc", "nope/\(id)"] {
            #expect(DeepLink(url: URL(string: "paceleft://account/\(bad)")!) == .dashboard)
        }
        #expect(DeepLink.connection(.codex, id).url.absoluteString == "paceleft://account/codex/\(id)")
    }
}
