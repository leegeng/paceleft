import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Several Macs feeding one account")
struct SeveralMacsTests {
    let base = CompanionSyncTests()
    var t0: Date { base.t0 }
    var mini: MacSource { base.account(base.mini, "aa", "jo***@x.example") }
    var laptop: MacSource { base.account(base.laptop, "aa", "jo***@x.example") }

    func used(_ s: ProviderState?) -> Double? { s?.snapshot?.primary(.shortTerm)?.usedPercent }

    @Test func theNewestObservationOfAnyMacIsShownInAppAndWidget() async throws {
        let (c, history, cache, _) = try base.coordinator()
        let source = FakeCompanionSource()
        let card = Connection(provider: .claude, source: mini)
        let older = base.payload(at: t0, used: 10, from: mini), newer = base.payload(at: t0.addingTimeInterval(60), used: 20, from: laptop)
        source.set(older)
        source.set(newer)
        let r = await c.refresh(from: source, connections: [card])
        #expect(r.states.count == 1 && used(r.states.first) == 20)
        #expect(used(try cache.read()?.state(key: card.key)) == 20)
        // One entry, with both Macs and when each last reported.
        #expect(r.feeds.count == 1 && r.feeds.first?.source == laptop)
        #expect(r.feeds.first?.macs.map(\.deviceName) == ["MacBook Air", "Mac mini"])
        #expect(r.feeds.first?.macs.map(\.observedAt) == [newer.observedAt, older.observedAt])

        // The first Mac takes over again; the widget follows before the app does.
        let latest = base.payload(at: t0.addingTimeInterval(120), used: 30, from: mini)
        source.set(latest)
        let envelope = try #require(try cache.read())
        #expect(used(CompanionOverlay.apply([newer, latest], to: envelope, connections: [card]).providers[0]) == 30)
        let again = await c.refresh(from: source, connections: [card])
        #expect(used(again.states.first) == 30 && again.feeds.first?.id == r.feeds.first?.id)
        #expect(try await history.observations(accountId: again.states[0].accountId, metricId: "claude.short.all").map(\.usedPercent) == [20, 30])
    }

    @Test func stoppedOnlyWhenNoMacHasARecord() async throws {
        let (c, _, cache, _) = try base.coordinator()
        let source = FakeCompanionSource()
        let card = Connection(provider: .claude, source: mini)
        let fromLaptop = base.payload(at: t0.addingTimeInterval(-60), used: 20, from: laptop)
        source.set(base.payload(at: t0, used: 10, from: mini))
        source.set(fromLaptop)
        _ = await c.refresh(from: source, connections: [card])

        // The Mac the card was turned on with is gone; the other one still reports.
        source.removeAll(of: mini)
        let one = await c.refresh(from: source, connections: [card])
        #expect(one.states.first?.status == .ok && one.states.first?.error == nil)
        let envelope = try #require(try cache.read())
        #expect(CompanionOverlay.apply([fromLaptop], to: envelope, connections: [card]).providers[0].status == .ok)

        source.removeAll(of: laptop)
        let none = await c.refresh(from: source, connections: [card])
        #expect(none.states.first?.error?.code == .sourceStopped && none.states.first?.snapshot != nil)
        #expect(CompanionOverlay.apply([], to: envelope, connections: [card]).providers[0].error?.code == .sourceStopped)
    }

    @Test func unknownAccountsStayApartPerMac() async throws {
        let (c, _, _, _) = try base.coordinator()
        let source = FakeCompanionSource()
        source.set(base.payload(at: t0, used: 10, from: base.mini))
        source.set(base.payload(at: t0.addingTimeInterval(60), used: 20, from: base.laptop))
        source.set(base.payload(.codex, at: t0, used: 30, from: laptop))
        let a = Connection(provider: .claude, source: base.mini), b = Connection(provider: .claude, source: base.laptop)
        let r = await c.refresh(from: source, connections: [a, b])
        #expect(r.states.map(used) == [10, 20])
        #expect(r.feeds.count == 3 && r.feeds.allSatisfy { $0.macs.count == 1 })
        #expect(!base.mini.isSameSource(as: mini)) // unknown and known are never taken for one
        #expect(ConnectionMigration.plan([a, b], MacDirectory(try await source.fetchAll())) == nil)
    }

    /// A Mac whose clock is far ahead is left out; the other Mac's value is shown.
    @Test func aFarFutureObservationIsRefused() async throws {
        let now = Date()
        func received(_ p: CompanionPayload) throws -> CompanionPayload? {
            CompanionCloudStore.payload(try p.encoded(), recordName: CompanionCloudStore.recordName(p.source.deviceId, p.provider, p.source.account?.id))
        }
        #expect(try received(base.payload(at: now.addingTimeInterval(660), used: 99, from: laptop)) == nil)
        #expect(try received(base.payload(at: now.addingTimeInterval(540), used: 99, from: laptop)) != nil)
        let good = try #require(try received(base.payload(at: now.addingTimeInterval(-60), used: 10, from: mini)))
        #expect(MacDirectory([good]).newest(.claude, laptop)?.source.deviceId == mini.deviceId)
    }

    @Test func aMacThatJoinsLaterIsIncludedByItself() async throws {
        let (c, _, _, _) = try base.coordinator()
        let source = FakeCompanionSource()
        source.set(base.payload(at: t0, used: 10, from: mini))
        let card = Connection(provider: .claude, source: mini)
        _ = await c.refresh(from: source, connections: [card])
        source.set(base.payload(at: t0.addingTimeInterval(60), used: 20, from: laptop))
        let r = await c.refresh(from: source, connections: [card])
        #expect(r.states.count == 1 && used(r.states.first) == 20 && r.updated.isEmpty)
    }

    @Test func accountsOfOtherProvidersAndOtherIdsAreNotMixed() {
        let macs = MacDirectory([base.payload(.codex, at: t0, from: mini), base.payload(at: t0, from: base.account(base.mini, "bb", nil))])
        #expect(macs.newest(.claude, mini) == nil && macs.newest(.codex, laptop) != nil)
    }

    // MARK: Payload

    @Test func payloadsOfOlderMacsStillDecode() throws {
        let json = """
        {"schemaVersion":1,"provider":"claude","observationId":"00000000-0000-0000-0000-0000000000FF","observedAt":1800000000000,
         "source":{"deviceId":"00000000-0000-0000-0000-00000000000A","deviceName":"Mac mini","account":{"id":"aa"}},
         "windows":[{"id":"claude.short.all","label":"5-hour","kind":"short_term","scope":"all","usedPercent":10,"remainingPercent":90,"isPrimary":true,"isDetail":false}]}
        """
        let p = try CompanionPayload.decode(Data(json.utf8), now: t0)
        #expect(p.previousAccountIds == nil && p.source.account?.id == "aa" && p.observedAt == t0)
    }

    @Test func previousAccountIdsAreOptionalAndChecked() throws {
        var p = base.payload(at: t0, from: mini)
        #expect(!String(decoding: try p.encoded(), as: UTF8.self).contains("previousAccountIds"))
        p.previousAccountIds = ["0a", "0b"]
        let back = try CompanionPayload.decode(try p.encoded(), now: t0)
        #expect(back == p && back.schemaVersion == 1)

        func refused(_ ids: [String], _ source: MacSource) throws {
            var bad = base.payload(at: t0, from: source)
            bad.previousAccountIds = ids
            #expect(throws: CompanionPayload.DecodeError.invalid("previousAccountIds")) { try CompanionPayload.decode(try bad.encoded(), now: t0) }
        }
        try refused(["not hex"], mini)
        try refused(Array(repeating: "0a", count: CompanionPayload.maxPreviousAccountIds + 1), mini)
        try refused(["0a"], base.mini) // an unknown account has no earlier id
    }

    // MARK: Diagnostics

    @Test(.language(.ko)) func diagnosticsListTheMacsOfEachAccountWithoutTheirNames() {
        let work = base.account(base.laptop, "bb", "jo***@work.example")
        let feeds = MacDirectory([base.payload(at: t0, from: mini), base.payload(at: t0.addingTimeInterval(-3600), from: laptop),
                                  base.payload(at: t0.addingTimeInterval(-60), from: work)]).feeds
        let cards = [Connection(provider: .claude, source: mini, createdAt: t0),
                     Connection(provider: .claude, source: work, createdAt: t0.addingTimeInterval(1)),
                     Connection(provider: .grok, source: mini, createdAt: t0)]
        let accounts = AccountContribution.list(cards, feeds: feeds)
        #expect(accounts.map { $0.macs.map(\.deviceName) } == [["Mac mini", "MacBook Air"], ["MacBook Air"], []])

        let s = DiagnosticsSummary.make([], now: t0, accounts: accounts)
        let report = s.report()
        #expect(report.contains("Claude 계정 1: Mac 1 마지막 보고 2027-01-15T08:00:00Z / Mac 2 마지막 보고 2027-01-15T07:00:00Z"))
        #expect(report.contains("Claude 계정 2: Mac 2 마지막 보고 2027-01-15T07:59:00Z")) // the same Mac keeps its number
        #expect(report.contains("Grok 계정 1: 보내는 Mac 없음"))
        AppLanguage.$override.withValue(.en) {
            #expect(s.report().contains("Claude account 1: Mac 1 last reported 2027-01-15T08:00:00Z / Mac 2 last reported"))
        }
        for hidden in ["Mac mini", "MacBook", "jo***", "example", mini.deviceId.uuidString, laptop.deviceId.uuidString] {
            #expect(!report.contains(hidden))
        }
        #expect(DiagnosticsSummary.make([], now: t0).report().contains("아직 iCloud를 읽지 않음"))
    }
}
