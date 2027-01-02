import Foundation
import Testing
@testable import PaceLeftKit

/// In-memory stand-in for the iCloud store.
final class FakeCompanionSource: CompanionSource, @unchecked Sendable {
    private let lock = NSLock()
    private var payloads: [String: CompanionPayload] = [:]
    private var error: CompanionSyncError?

    func set(_ p: CompanionPayload) { lock.withLock { payloads["\(p.source.deviceId).\(p.provider).\(p.source.account?.id ?? "")"] = p } }
    func fail(_ e: CompanionSyncError?) { lock.withLock { error = e } }
    func removeAll(of mac: MacSource) { lock.withLock { payloads = payloads.filter { $0.value.source.deviceId != mac.deviceId } } }

    func fetchAll() async throws(CompanionSyncError) -> [CompanionPayload] {
        let (p, e) = lock.withLock { (payloads, error) }
        if let e { throw e }
        return Array(p.values)
    }
}

@Suite("Mac companion sync")
struct CompanionSyncTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let mini = MacSource(deviceId: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!, deviceName: "Mac mini")
    let laptop = MacSource(deviceId: UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!, deviceName: "MacBook Air")

    func window(_ id: String, _ kind: WindowKind, used: Double, resets: TimeInterval) -> UsageWindow {
        UsageWindow(id: id, label: kind == .shortTerm ? "5-hour" : "Weekly", kind: kind, scope: "all",
                    durationSeconds: kind == .shortTerm ? 18_000 : 604_800, usedPercent: used, remainingPercent: 100 - used,
                    resetsAt: t0.addingTimeInterval(resets), isPrimary: true)
    }

    func payload(_ provider: Provider = .claude, at: Date, used: Double = 24, from mac: MacSource? = nil) -> CompanionPayload {
        CompanionPayload(source: mac ?? mini, provider: provider, observationId: UUID(), plan: provider == .codex ? "plus" : nil, observedAt: at,
                         windows: [window("\(provider.rawValue).short.all", .shortTerm, used: used, resets: 3600),
                                   window("\(provider.rawValue).weekly.all", .weekly, used: 41, resets: 86_400)])
    }

    // MARK: Payload

    @Test func payloadRoundTripsAndKeepsOnlyQuotaFields() throws {
        let p = payload(at: t0)
        let data = try p.encoded()
        #expect(try CompanionPayload.decode(data, expected: .claude, now: t0) == p)
        let keys = Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
        #expect(keys == ["schemaVersion", "source", "provider", "observationId", "observedAt", "windows"])
        let snap = p.snapshot(accountId: "local-1")
        #expect(snap.source == .companion && snap.fetchedAt == t0 && snap.id == p.observationId)
    }

    @Test func decodeRefusesBadPayloads() throws {
        let good = payload(at: t0)
        #expect(throws: CompanionPayload.DecodeError.invalid("provider")) {
            try CompanionPayload.decode(try good.encoded(), expected: .codex, now: t0)
        }
        #expect(throws: CompanionPayload.DecodeError.invalid("observedAt")) {
            try CompanionPayload.decode(try payload(at: t0.addingTimeInterval(3600)).encoded(), now: t0)
        }
        var bad = good
        bad.windows[0].usedPercent = 140
        #expect(throws: CompanionPayload.DecodeError.invalid("percent")) {
            try CompanionPayload.decode(try bad.encoded(), now: t0)
        }
        var foreign = good
        foreign.windows[0].id = "codex.short.all"
        #expect(throws: CompanionPayload.DecodeError.invalid("window id")) {
            try CompanionPayload.decode(try foreign.encoded(), now: t0)
        }
        var future = good
        future.schemaVersion = 2
        #expect(throws: CompanionPayload.DecodeError.unsupportedSchema(2)) {
            try CompanionPayload.decode(try CompanionPayload.encoder.encode(future), now: t0)
        }
        var unnamed = good
        unnamed.source.deviceName = "  "
        #expect(throws: CompanionPayload.DecodeError.invalid("deviceName")) {
            try CompanionPayload.decode(try unnamed.encoded(), now: t0)
        }
        #expect(throws: CompanionPayload.DecodeError.malformed) {
            try CompanionPayload.decode(Data("not json".utf8), now: t0)
        }
    }

    // MARK: Coordinator

    func coordinator() throws -> (RefreshCoordinator, HistoryStore, SnapshotCache, TestClock) {
        let clock = TestClock(t0.addingTimeInterval(180))
        let history = HistoryStore(modelContainer: try HistorySchema.inMemoryContainer())
        let cache = SnapshotCache(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("paceleft-companion-\(UUID().uuidString)"))
        let c = RefreshCoordinator(history: history, cache: cache, now: { clock.now })
        return (c, history, cache, clock)
    }

    @Test func publishesMacObservationWithMacTimeAndRecordsItOnce() async throws {
        let (c, history, cache, _) = try coordinator()
        let source = FakeCompanionSource()
        let p = payload(at: t0)
        source.set(p)
        let conn = Connection(provider: .claude, source: mini)

        let first = await c.refresh(from: source, connections: [conn])
        let s = try #require(first.states.first)
        #expect(first.states.count == 1)
        #expect(first.feeds.map(\.source) == [mini])
        #expect(s.status == .ok && s.connectionKey == conn.key)
        #expect(s.lastSuccessAt == t0) // when the Mac observed it, not when the phone received it
        #expect(s.snapshot?.source == .companion)
        #expect(try cache.read()?.state(key: conn.key)?.snapshot?.id == p.observationId)

        _ = await c.refresh(from: source, connections: [conn])
        let obs = try await history.observations(accountId: s.accountId)
        #expect(obs.count == 2) // two windows, one observation, not duplicated by the second pull
    }

    func account(_ source: MacSource, _ id: String, _ label: String?) -> MacSource {
        MacSource(deviceId: source.deviceId, deviceName: source.deviceName, account: MacAccount(id: id, label: label))
    }

    @Test func accountsAreListedButShownOnlyWhenTurnedOn() async throws {
        let (c, _, cache, _) = try coordinator()
        let source = FakeCompanionSource()
        source.fail(.unavailable)
        #expect(await c.refresh(from: source, connections: []).succeeded == false)

        source.fail(nil)
        let work = account(mini, "aa", "jo***@work.example"), home = account(mini, "bb", "jo***@home.example")
        source.set(payload(.claude, at: t0, used: 10, from: work))
        source.set(payload(.claude, at: t0.addingTimeInterval(60), used: 90, from: home))
        let none = await c.refresh(from: source, connections: [])
        #expect(none.states.isEmpty && none.feeds.map(\.source) == [home, work]) // listed, nothing shown

        // Only the work account is on; the newer value of the other account never reaches its card.
        let card = Connection(provider: .claude, source: work)
        #expect(card.alias == "jo***@work.example")
        let r = await c.refresh(from: source, connections: [card])
        #expect(r.states.count == 1)
        #expect(try cache.read()?.state(key: card.key)?.snapshot?.primary(.shortTerm)?.usedPercent == 10)
        let env = SnapshotEnvelope(generatedAt: t0, providers: r.states)
        #expect(CompanionOverlay.apply([payload(.claude, at: t0.addingTimeInterval(90), from: home),
                                        payload(.claude, at: t0, from: work)], to: env, connections: [card]) == env)
    }

    @Test func aCardWithAnUnknownAccountTakesTheOnlyAccountAndIsNeverGuessed() async throws {
        let (c, _, _, _) = try coordinator()
        let source = FakeCompanionSource()
        let old = Connection(provider: .claude, source: mini)
        let work = account(mini, "aa", "jo***@work.example"), home = account(mini, "bb", "jo***@home.example")
        source.set(payload(.claude, at: t0, from: work))
        let one = await c.refresh(from: source, connections: [old])
        let updated = try #require(one.updated.first)
        #expect(updated.id == old.id && updated.source == work && updated.alias == "jo***@work.example")
        #expect(one.states.first?.status == .ok)

        source.set(payload(.claude, at: t0, from: home))
        let two = await c.refresh(from: source, connections: [old])
        #expect(two.updated.isEmpty && two.states.first?.error?.code == .sourceStopped)
    }

    @Test func accountIdentityIsHashedAndMasked() throws {
        let salt = SubjectHasher(salt: Data(repeating: 7, count: 32))
        let cli = try #require(AccountIdentity.claudeAuthStatus(Data(
            #"{"loggedIn":true,"email":"Someone@work.example","orgId":"ORG-1","orgName":"Someone@work.example's Organization"}"#.utf8)))
        let a = cli.account(salt)
        #expect(a.id == cli.account(salt).id)
        #expect(a.label == "So***@work.example" && MacAccount.isValidId(a.id))
        #expect(a.id != cli.account(SubjectHasher(salt: Data(repeating: 8, count: 32))).id) // differs per salt

        func codex(_ workspace: String, _ name: String) throws -> MacAccount {
            try #require(AccountIdentity.codexAccount(Data("""
            {"account":{"type":"chatgpt","email":"someone@work.example","workspaceName":\(name)},"userId":"u-1","workspaceRouting":{"chatgptAccountId":"\(workspace)"}}
            """.utf8))).account(salt)
        }
        let personal = try codex("w-1", "null"), team = try codex("w-2", #""Acme""#)
        #expect(personal.id != team.id && team.label == "Acme · so***@work.example") // same person, two plans

        #expect(AccountIdentity.grokWhoami(Data(#"{"isAuthenticated":true,"userInfo":{"userId":42,"email":"ab@x.example"}}"#.utf8))?
            .account(salt).label == "a***@x.example")
        #expect(AccountIdentity.claudeAuthStatus(Data(#"{"loggedIn":false}"#.utf8)) == nil)
        #expect(AccountIdentity.grokWhoami(Data("Not logged in".utf8)) == nil)
    }

    @Test func recordsMustBeFiledUnderTheirOwnAccount() throws {
        let p = payload(.claude, at: t0.addingTimeInterval(-86_400 * 400), from: account(mini, "aa", nil))
        let data = try p.encoded()
        let base = mini.deviceId.uuidString + ".claude"
        #expect(CompanionCloudStore.payload(data, recordName: base + ".aa") == p)
        for name in [base, base + ".bb", mini.deviceId.uuidString + ".codex.aa"] {
            #expect(CompanionCloudStore.payload(data, recordName: name) == nil)
        }
        let bad = payload(.claude, at: t0, from: account(mini, "not hex", nil))
        #expect(throws: CompanionPayload.DecodeError.invalid("account")) { try bad.validate(expected: nil, now: t0) }
    }

    @Test func iCloudFailureKeepsLastValuesAndSaysWhy() async throws {
        let (c, _, cache, _) = try coordinator()
        let source = FakeCompanionSource()
        source.set(payload(at: t0))
        let conn = Connection(provider: .claude, source: mini)
        _ = await c.refresh(from: source, connections: [conn])

        source.fail(.noAccount)
        let result = await c.refresh(from: source, connections: [conn])
        let s = try #require(result.states.first)
        #expect(s.status == .error && s.error?.code == .iCloudAccount)
        #expect(s.snapshot?.fetchedAt == t0) // last Mac values stay visible
        #expect(try cache.read()?.state(key: conn.key)?.snapshot != nil)
    }

    @Test func macThatRemovedItsValuesShowsStoppedAndResumes() async throws {
        let (c, _, cache, clock) = try coordinator()
        let source = FakeCompanionSource()
        source.set(payload(at: t0))
        source.set(payload(at: t0, from: laptop))
        let conn = Connection(provider: .claude, source: mini)
        let other = Connection(provider: .claude, source: laptop)
        _ = await c.refresh(from: source, connections: [conn, other])

        source.removeAll(of: mini)
        let result = await c.refresh(from: source, connections: [conn, other])
        let s = try #require(result.states.first { $0.connectionId == conn.id })
        #expect(s.status == .error && s.error?.code == .sourceStopped)
        #expect(s.snapshot?.fetchedAt == t0) // last values stay visible
        #expect(result.states.first { $0.connectionId == other.id }?.status == .ok)
        #expect(UsagePresentation.statusText(s, now: t0) == SafeError(code: .sourceStopped).message)

        clock.advance(600)
        source.set(payload(at: t0.addingTimeInterval(600), used: 50))
        _ = await c.refresh(from: source, connections: [conn, other])
        let back = try #require(try cache.read()?.state(key: conn.key))
        #expect(back.status == .ok && back.error == nil && back.snapshot?.fetchedAt == t0.addingTimeInterval(600))
    }

    @Test func turnedOffConnectionsLeaveTheCacheAndLostCachesComeBack() async throws {
        let (c, _, cache, _) = try coordinator()
        let source = FakeCompanionSource()
        source.set(payload(.claude, at: t0))
        source.set(payload(.codex, at: t0))
        let claude = Connection(provider: .claude, source: mini), codex = Connection(provider: .codex, source: mini)
        _ = await c.refresh(from: source, connections: [claude, codex])

        // Only codex is still in the list: the other is dropped from the cache the widget reads.
        #expect(try await c.reconcile([codex]) == true)
        #expect(try await c.reconcile([codex]) == false)
        #expect(try cache.read()?.providers.map(\.connectionKey) == [codex.key])

        // A deleted cache is rebuilt from history, without the one that was turned off.
        await c.remove(claude)
        try cache.clear()
        try await c.restoreCacheFromHistory([claude, codex])
        #expect(try cache.read()?.providers.map(\.connectionKey) == [codex.key])
        #expect(try cache.read()?.state(key: codex.key)?.snapshot?.fetchedAt == t0)
    }

    @Test func historyStoreIsNeverMirroredToICloud() {
        let config = HistorySchema.configuration(url: FileManager.default.temporaryDirectory.appendingPathComponent("h.store"))
        #expect(config.cloudKitContainerIdentifier == nil)
    }

    @Test func cardsAreNamedAfterTheAccountElseTheMac() {
        #expect(Connection(provider: .claude, source: mini).displayName == "Claude · Mac mini")
        #expect(Connection(provider: .claude, source: account(mini, "aa", "jo***@x.example")).alias == "jo***@x.example")
    }
}

@Suite("Widget overlay of Mac values")
struct CompanionOverlayTests {
    let base = CompanionSyncTests()
    var t0: Date { base.t0 }

    func state(_ c: Connection, observedAt: Date?, used: Double = 10, status: FetchStatus = .ok) -> ProviderState {
        let snap = observedAt.map { at in
            base.payload(c.provider, at: at, used: used).snapshot(accountId: "acct-\(c.id)")
        }
        return ProviderState(provider: c.provider, accountId: "acct-\(c.id)", status: status, lastSuccessAt: observedAt,
                             snapshot: snap, error: status == .ok ? nil : SafeError(code: .network), connectionId: c.id)
    }

    @Test func newerMacValueReplacesOnlyThatMacsCard() {
        let mac = Connection(provider: .claude, source: base.mini, createdAt: t0)
        let other = Connection(provider: .claude, source: base.laptop, createdAt: t0)
        let notListed = Connection(provider: .codex, source: base.laptop)
        let env = SnapshotEnvelope(generatedAt: t0, providers: [
            state(mac, observedAt: t0, status: .error), state(other, observedAt: t0), state(notListed, observedAt: t0)])
        let newer = base.payload(.claude, at: t0.addingTimeInterval(600), used: 70)
        let codexNewer = base.payload(.codex, at: t0.addingTimeInterval(600), used: 90, from: base.laptop)
        let laptopSame = base.payload(.claude, at: t0, from: base.laptop)
        let out = CompanionOverlay.apply([newer, codexNewer, laptopSame], to: env, connections: [mac, other])

        let shown = out.providers[0]
        #expect(shown.snapshot?.fetchedAt == newer.observedAt)
        #expect(shown.snapshot?.windows.first?.usedPercent == 70)
        #expect(shown.snapshot?.accountId == "acct-\(mac.id)")
        #expect(shown.status == .ok && shown.error == nil && shown.lastSuccessAt == newer.observedAt)
        #expect(out.providers[1] == env.providers[1])   // another Mac's card
        #expect(out.providers[2] == env.providers[2])   // not in the list: left alone
    }

    @Test func olderOrSameMacValueChangesNothing() {
        let mac = Connection(provider: .claude, source: base.mini, createdAt: t0)
        let env = SnapshotEnvelope(generatedAt: t0, providers: [state(mac, observedAt: t0)])
        let same = base.payload(.claude, at: t0, used: 99)
        let older = base.payload(.claude, at: t0.addingTimeInterval(-60), used: 99)
        #expect(CompanionOverlay.apply([same, older], to: env, connections: [mac]) == env)
        #expect(CompanionOverlay.apply(nil, to: env, connections: [mac]) == env) // iCloud not read
    }

    @Test func missingMacRecordShowsStoppedWithLastValues() {
        let mac = Connection(provider: .claude, source: base.mini, createdAt: t0)
        let env = SnapshotEnvelope(generatedAt: t0, providers: [state(mac, observedAt: t0)])
        let stopped = CompanionOverlay.apply([], to: env, connections: [mac]).providers[0]
        #expect(stopped.status == .error && stopped.error?.code == .sourceStopped)
        #expect(stopped.snapshot == env.providers[0].snapshot)
        #expect(WidgetContent.widgetStatus(stopped, freshness: FreshnessEvaluator.evaluate(stopped, now: t0)) == L("Mac stopped", "Mac 중단"))

        // The Mac sends again (even its same last value): back to ok.
        let resumed = CompanionOverlay.apply([base.payload(.claude, at: t0)],
                                             to: SnapshotEnvelope(generatedAt: t0, providers: [stopped]), connections: [mac])
        #expect(resumed.providers[0].status == .ok && resumed.providers[0].error == nil)
    }

    @Test func cardWithoutValuesYetGetsTheMacValue() {
        let mac = Connection(provider: .claude, source: base.mini, createdAt: t0)
        let env = SnapshotEnvelope(generatedAt: t0, providers: [state(mac, observedAt: nil, status: .error)])
        let p = base.payload(.claude, at: t0)
        #expect(CompanionOverlay.apply([p], to: env, connections: [mac]).providers[0].snapshot?.fetchedAt == t0)
    }
}
