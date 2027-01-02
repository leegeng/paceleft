import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Connection migration")
struct ConnectionMigrationTests {
    let base = CompanionSyncTests()
    var t0: Date { base.t0 }
    let later: TimeInterval = 86_400

    /// The stores of one iPhone, in a temporary folder.
    struct Phone {
        let directory = tempDirectory()
        let store: ConnectionStore
        let cache: SnapshotCache
        let history: HistoryStore

        init() throws {
            store = ConnectionStore(directory: directory)
            cache = SnapshotCache(directory: directory)
            history = HistoryStore(modelContainer: try HistorySchema.inMemoryContainer())
        }

        func migrator(failAt step: ConnectionMigrator.Step? = nil) -> ConnectionMigrator {
            ConnectionMigrator(connections: store, history: history, cache: cache, now: { Date(timeIntervalSince1970: 1_800_000_000) }) {
                if $0 == step { throw CocoaError(.fileWriteUnknown) }
            }
        }

        func coordinator() -> RefreshCoordinator {
            RefreshCoordinator(history: history, cache: cache, migrator: migrator(), now: { Date(timeIntervalSince1970: 1_800_000_180) })
        }

        var backups: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.contains("backup") }
        }

        /// Everything a widget or screen can see, and every history row.
        func contents(_ accountId: String) async throws -> [String] {
            let rows = try await history.observations(accountId: accountId).map { "\($0.observationId) \($0.metricId) \($0.quotaDefinitionVersion)" }
            return store.all().map { "\($0)" } + [ "\(ConnectionMap.read(directory: directory).replaced)"]
                + (try cache.read()?.providers ?? []).map { "\($0.connectionKey) \($0.status) \(String(describing: $0.snapshot?.id))" } + rows
        }
    }

    func mac(_ source: MacSource, _ account: String) -> MacSource { base.account(source, account, "jo***@x.example") }

    func connection(_ source: MacSource, _ alias: String? = nil, age: TimeInterval = 0, widget: Bool = true) -> Connection {
        var c = Connection(provider: .claude, source: source, createdAt: t0.addingTimeInterval(-age))
        if let alias { c.alias = alias }
        c.showInWidget = widget
        return c
    }

    func payload(_ source: MacSource, at offset: TimeInterval = 0, used: Double = 10, previous: [String]? = nil) -> CompanionPayload {
        var p = base.payload(at: t0.addingTimeInterval(offset), used: used, from: source)
        p.previousAccountIds = previous
        return p
    }

    /// Two cards, one per Mac, each with history and a cached state, before the Macs share ids.
    func twoCards(_ phone: Phone) async throws -> (kept: Connection, merged: Connection, accountId: String) {
        let kept = connection(mac(base.mini, "a1"), age: later), merged = connection(mac(base.laptop, "b1"))
        try phone.store.save([merged, kept])
        let source = FakeCompanionSource()
        let c = RefreshCoordinator(history: phone.history, cache: phone.cache)
        for i in 0..<3 {
            source.set(payload(mac(base.mini, "a1"), at: Double(i) * 600 - 7200, used: Double(i)))
            source.set(payload(mac(base.laptop, "b1"), at: Double(i) * 600 - 6900, used: Double(i) + 50))
            _ = await c.refresh(from: source, connections: [kept, merged])
        }
        return (kept, merged, try await phone.history.resolveAccount(provider: .claude, connectionId: kept.id, now: t0))
    }

    var shared: [CompanionPayload] {
        [payload(mac(base.mini, "cc"), at: -60, used: 70, previous: ["a1"]), payload(mac(base.laptop, "cc"), used: 80, previous: ["b1"])]
    }

    @Test func aSingleConnectionMovesToTheNewId() async throws {
        let phone = try Phone()
        let card = connection(mac(base.mini, "a1"), "Home", widget: false)
        try phone.store.save([card])
        #expect(try await phone.migrator().migrate([payload(mac(base.mini, "cc"), previous: ["a1"])]))
        let moved = try #require(phone.store.all().first)
        #expect(phone.store.all().count == 1 && moved.source.account?.id == "cc")
        #expect(moved.id == card.id && moved.alias == "Home" && !moved.showInWidget && moved.createdAt == card.createdAt)
        #expect(ConnectionMap.read(directory: phone.directory).replaced.isEmpty)
    }

    @Test func duplicatesMergeIntoTheOldestWithAllHistory() async throws {
        let phone = try Phone()
        let (kept, merged, accountId) = try await twoCards(phone)
        #expect(try await phone.history.observations(accountId: accountId).count == 6)

        let source = FakeCompanionSource()
        shared.forEach(source.set)
        let result = await phone.coordinator().refresh(from: source, connections: phone.store.all())
        #expect(result.migrated && result.states.count == 1 && result.states[0].connectionId == kept.id)
        #expect(result.states[0].snapshot?.primary(.shortTerm)?.usedPercent == 80)
        #expect(phone.store.all().map(\.id) == [kept.id])
        #expect(try phone.cache.read()?.providers.map(\.connectionKey) == [kept.key])

        // 3 + 3 earlier observations and the new one, two windows each, none twice.
        let rows = try await phone.history.observations(accountId: accountId)
        #expect(rows.count == 14 && Set(rows.map { "\($0.observationId)\($0.metricId)" }).count == 14)
        #expect(try await phone.history.eventCount(accountId: accountId) == 7)
        #expect(try await phone.history.eventCount() == 7)
        #expect(try await phone.history.activeAccountsByConnection().keys.sorted() == [kept.id])
        #expect(ConnectionMap.read(directory: phone.directory).resolve(merged.key) == kept.key)

        // Nothing more to do next time.
        #expect(try await phone.migrator().migrate(shared) == false)
    }

    @Test func connectionsThatAlreadyShareAnIdMergeWithoutICloud() async throws {
        let phone = try Phone()
        let old = connection(mac(base.mini, "cc"), age: later), new = connection(mac(base.laptop, "cc"))
        try phone.store.save([new, old])
        #expect(try await phone.migrator().migrate())
        #expect(phone.store.all().map(\.id) == [old.id])
    }

    @Test func connectionsMadeAtTheSameTimeKeepTheLowerId() {
        let cards = [connection(mac(base.mini, "cc")), connection(mac(base.laptop, "cc"))]
        let plan = ConnectionMigration.plan(cards, MacDirectory([]))
        #expect(plan?.changes.first?.keptId == cards.map(\.id).min())
    }

    @Test func theUsersNameWinsOverAnAutomaticOne() {
        func alias(_ old: String?, _ new: String?, clearOld: Bool = false) -> String? {
            var a = connection(mac(base.mini, "a1"), old, age: later)
            if clearOld { a.alias = nil }
            let cards = [a, connection(mac(base.laptop, "b1"), new)]
            return ConnectionMigration.plan(cards, MacDirectory(shared))?.apply(to: cards).first?.alias
        }
        #expect(alias(nil, "Work") == "Work")               // only the newer one was renamed
        #expect(alias("Home", nil) == "Home")
        #expect(alias("Home", "Work") == "Home")            // both renamed: the oldest
        #expect(alias("Mac mini", "MacBook Air") == "Mac mini") // both automatic (Mac names): the oldest
        #expect(alias("Mac mini", "Work") == "Work")
        #expect(alias(nil, nil) == "jo***@x.example")
        #expect(alias(nil, "Work", clearOld: true) == nil)  // cleared on purpose counts as renamed
    }

    @Test func shownInWidgetIfAnyWas() {
        for (old, new) in [(true, false), (false, true), (false, false), (true, true)] {
            let cards = [connection(mac(base.mini, "a1"), age: later, widget: old), connection(mac(base.laptop, "b1"), widget: new)]
            #expect(ConnectionMigration.plan(cards, MacDirectory(shared))?.apply(to: cards).first?.showInWidget == (old || new))
        }
    }

    @Test func aWidgetSetUpWithAMergedAccountKeepsShowingIt() async throws {
        let phone = try Phone()
        let (kept, merged, _) = try await twoCards(phone)
        _ = try await phone.migrator().migrate(shared)
        let map = ConnectionMap.read(directory: phone.directory)
        func rows(_ keys: [String]) throws -> [String] {
            WidgetContent.summaries(try phone.cache.read(), connections: phone.store.all(), selectedKeys: keys, map: map, now: t0).map(\.key)
        }
        #expect(try rows([merged.key]) == [kept.key])
        #expect(try rows([merged.key, kept.key]) == [kept.key]) // once, not twice
        #expect(try rows(["claude:\(UUID().uuidString)"]).isEmpty)

        // Followed through several merges; a key still in the list is itself; a loop ends.
        func merge(_ from: String, _ to: String) -> ConnectionMigration {
            ConnectionMigration(changes: [.init(provider: .claude, keptId: to, createdAt: t0, accountId: "aa", mergedIds: [from])])
        }
        let chain = ConnectionMap().adding(merge("1", "2")).adding(merge("2", "3"))
        #expect(chain.resolve("claude:1") == "claude:3" && chain.resolve("claude:1", known: ["claude:1"]) == "claude:1")
        #expect(chain.adding(merge("3", "1")).resolve("claude:2") == "claude:1")
    }

    @Test func aWidgetThatRunsBeforeTheAppShowsTheNewestValueAndWritesNothing() async throws {
        let phone = try Phone()
        let (kept, merged, _) = try await twoCards(phone)
        func files() throws -> [String: Data] {
            try FileManager.default.contentsOfDirectory(at: phone.directory, includingPropertiesForKeys: nil)
                .reduce(into: [:]) { $0[$1.lastPathComponent] = try Data(contentsOf: $1) }
        }
        let before = try files()
        let envelope = try #require(try phone.cache.read())

        // Even the plain overlay, with both cards still listed, finds the account under its new id.
        for state in CompanionOverlay.apply(shared, to: envelope, connections: phone.store.all()).providers {
            #expect(state.status == .ok && state.snapshot?.primary(.shortTerm)?.usedPercent == 80)
        }
        let shown = CompanionOverlay.current(shared, envelope: envelope, connections: phone.store.all(),
                                             map: ConnectionMap.read(directory: phone.directory))
        let rows = WidgetContent.summaries(shown.envelope, connections: shown.connections, selectedKeys: [merged.key], map: shown.map, now: t0)
        #expect(rows.map(\.key) == [kept.key] && rows.first?.short?.usedPercent == 80)
        #expect(WidgetContent.summaries(shown.envelope, connections: shown.connections, now: t0).count == 1)
        #expect(try files() == before)
    }

    @Test func unrelatedAccountsAreLeftAlone() async throws {
        let phone = try Phone()
        let unknown = connection(base.mini), other = connection(mac(base.mini, "dd"))
        let sameIdOtherMac = connection(mac(base.laptop, "a1")) // ids of different Macs aren't related
        var codex = Connection(provider: .codex, source: mac(base.mini, "a1"))
        codex.alias = "Codex"
        try phone.store.save([unknown, other, sameIdOtherMac, codex])
        let before = phone.store.all()
        #expect(try await phone.migrator().migrate([payload(mac(base.mini, "cc"), previous: ["a1"])]) == false)
        #expect(phone.store.all() == before && phone.backups.isEmpty)
    }

    /// The Mac's record under its earlier id may still be there for a while.
    @Test func aLeftoverRecordOfAnEarlierIdIsTheSameAccount() {
        let old = payload(mac(base.mini, "a1")), new = payload(mac(base.mini, "cc"), previous: ["a1"])
        let feeds = MacDirectory([old, new]).feeds
        #expect(feeds.count == 1 && feeds.first?.macs.count == 1 && feeds.first?.source.account?.id == "cc")
        // Used again later: then it isn't an earlier id.
        #expect(MacDirectory([payload(mac(base.mini, "a1"), at: 60), new]).feeds.count == 2)
        // Two records naming each other at the same moment change nothing.
        let loop = MacDirectory([payload(mac(base.mini, "a1"), previous: ["cc"]), new])
        #expect(loop.resolve(.claude, mac(base.mini, "a1")).account?.id == "a1" && loop.feeds.count == 2)
    }

    @Test func theListIsBackedUpBeforeAnythingChanges() async throws {
        let phone = try Phone()
        let (_, _, accountId) = try await twoCards(phone)
        let original = try Data(contentsOf: phone.store.fileURL)
        let untouched = try await phone.contents(accountId)
        await #expect(throws: (any Error).self) { try await phone.migrator(failAt: .history).migrate(shared) }
        #expect(try await phone.contents(accountId) == untouched)
        #expect(phone.backups.count == 1)
        let record = try #require(await phone.migrator().readRecord())
        #expect(record.finishedAt == nil && record.backup == phone.backups.first)
        #expect(try Data(contentsOf: phone.directory.appendingPathComponent(record.backup)) == original)
    }

    @Test(arguments: ConnectionMigrator.Step.allCases)
    func aRunCutShortIsFinishedLater(at step: ConnectionMigrator.Step) async throws {
        let phone = try Phone()
        let (kept, merged, accountId) = try await twoCards(phone)
        let original = try Data(contentsOf: phone.store.fileURL)
        let ids = Set(try await phone.history.observations(accountId: accountId).map(\.observationId))
        await #expect(throws: (any Error).self) { try await phone.migrator(failAt: step).migrate(shared) }

        // Whatever was done so far, a widget set up with either card still finds the account.
        let map = ConnectionMap.read(directory: phone.directory), list = phone.store.all()
        for key in [kept.key, merged.key] { #expect(list.map(\.key).contains(map.resolve(key, known: Set(list.map(\.key))))) }

        // Once recorded it finishes without iCloud; before that, nothing changed and it starts over.
        let recorded = step != .backup && step != .record
        #expect(try await phone.migrator().migrate() == recorded)
        _ = try await phone.migrator().migrate(shared)
        #expect(phone.store.all().map(\.id) == [kept.id] && phone.store.all().first?.source.account?.id == "cc")
        #expect(try phone.cache.read()?.providers.map(\.connectionKey) == [kept.key])
        #expect(try phone.cache.read()?.providers.first?.snapshot?.primary(.shortTerm)?.usedPercent == 52)
        let rows = try await phone.history.observations(accountId: accountId)
        #expect(rows.count == 12 && Set(rows.map(\.observationId)).isSuperset(of: ids))
        #expect(ConnectionMap.read(directory: phone.directory).resolve(merged.key) == kept.key)
        #expect(await phone.migrator().readRecord()?.finishedAt != nil)
        #expect(try phone.backups.contains { try Data(contentsOf: phone.directory.appendingPathComponent($0)) == original })

        // And doing it all again changes nothing.
        let done = try await phone.contents(accountId)
        #expect(try await phone.migrator().migrate(shared) == false)
        #expect(try await phone.contents(accountId) == done)
    }

    @Test func accountsTurnedOffBeforeARunIsFinishedStayOff() async throws {
        let phone = try Phone()
        _ = try await twoCards(phone)
        await #expect(throws: (any Error).self) { try await phone.migrator(failAt: .history).migrate(shared) }
        try phone.store.save([])
        #expect(try await phone.migrator().migrate())
        #expect(phone.store.all().isEmpty)
    }

    @Test func refreshesAtTheSameTimeMigrateOnce() async throws {
        let phone = try Phone()
        let (kept, _, accountId) = try await twoCards(phone)
        let migrator = phone.migrator(), payloads = shared
        await withTaskGroup(of: Void.self) { tasks in
            for _ in 0..<5 { tasks.addTask { _ = try? await migrator.migrate(payloads) } }
        }
        #expect(phone.store.all().map(\.id) == [kept.id] && phone.backups.count == 1)
        #expect(try await phone.history.observations(accountId: accountId).count == 12)
    }

    /// Holds every read until `count` refreshes are reading, so that all start from the same old list.
    private actor OverlappingSource: CompanionSource {
        private let payloads: [CompanionPayload]
        private let count: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(_ payloads: [CompanionPayload], count: Int) {
            self.payloads = payloads
            self.count = count
        }

        func fetchAll() async throws(CompanionSyncError) -> [CompanionPayload] {
            await withCheckedContinuation { waiting.append($0) }
            return payloads
        }

        /// Lets the reads go once all have started.
        func release() async {
            while waiting.count < count { await Task.yield() }
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    @Test func overlappingRefreshesLeaveNothingOfAMergedConnection() async throws {
        let phone = try Phone()
        let (kept, merged, accountId) = try await twoCards(phone)
        let payloads = shared // new observation ids each time
        let coordinator = phone.coordinator(), source = OverlappingSource(payloads, count: 2)
        // The merged one first: it would take the new observation before the kept one could.
        async let first = coordinator.refresh(from: source, connections: [merged, kept])
        async let second = coordinator.refresh(from: source, connections: [merged, kept])
        await source.release()
        let results = await [first, second]

        #expect(results.filter(\.migrated).count == 1) // the other one had nothing left to do
        for result in results {
            #expect(result.states.map(\.connectionId) == [kept.id] && result.states.map(\.accountId) == [accountId])
        }
        #expect(phone.store.all().map(\.id) == [kept.id] && phone.backups.count == 1)
        #expect(try phone.cache.read()?.providers.map(\.connectionKey) == [kept.key])
        #expect(try phone.cache.read()?.providers.first?.snapshot?.primary(.shortTerm)?.usedPercent == 80)

        // One active account, holding all earlier observations and the new one.
        let active = try await phone.history.activeAccountsByConnection()
        #expect(active.keys.sorted() == [kept.id] && active[kept.id]?.accountId == accountId)
        let rows = try await phone.history.observations(accountId: accountId)
        #expect(rows.count == 14 && Set(rows.map { "\($0.observationId)\($0.metricId)" }).count == 14)
        #expect(rows.contains { $0.observationId == payloads[1].observationId })
        #expect(try await phone.history.eventCount(accountId: accountId) == 7)
        #expect(try await phone.history.eventCount() == 7)
    }

    @Test func aFailedReadWithTheOldListLeavesNothingOfAMergedConnection() async throws {
        let phone = try Phone()
        let (kept, merged, _) = try await twoCards(phone)
        #expect(try await phone.migrator().migrate(shared))
        let source = FakeCompanionSource()
        source.fail(.unavailable)
        let result = await phone.coordinator().refresh(from: source, connections: [merged, kept])
        #expect(!result.succeeded && result.states.map(\.connectionId) == [kept.id])
        #expect(try phone.cache.read()?.providers.map(\.connectionKey) == [kept.key])
        #expect(try await phone.history.activeAccountsByConnection().keys.sorted() == [kept.id])
    }

    @Test func joinedHistoryCountsDefinitionVersionsAlongOneTimeline() async throws {
        let h = HistoryStore(modelContainer: try HistorySchema.inMemoryContainer())
        let a = try await h.resolveAccount(provider: .codex, connectionId: "a", now: t0)
        let b = try await h.resolveAccount(provider: .codex, connectionId: "b", now: t0)
        func record(_ account: String, _ at: TimeInterval, _ plan: String) async throws {
            let id = UUID()
            var snap = makeSnapshot(.codex, account: account, fetchedAt: t0.addingTimeInterval(at), used: 1, id: id)
            snap.plan = plan
            try await h.record(RefreshRecord(observationId: id, accountId: account, provider: .codex, attemptedAt: snap.fetchedAt, status: .ok, snapshot: snap))
        }
        try await record(a, 0, "Plus")
        try await record(b, 60, "Plus")
        try await record(b, 120, "Pro")
        try await record(a, 180, "Pro")
        for _ in 0..<2 { // the second time has nothing left to move
            #expect(try await h.mergeConnections(provider: .codex, from: ["b"], into: "a", now: t0) == a)
            #expect(try await h.observations(accountId: a).map(\.quotaDefinitionVersion) == [1, 1, 2, 2])
        }
        #expect(try await h.latestSnapshot(accountId: a)?.fetchedAt == t0.addingTimeInterval(180))
    }
}
