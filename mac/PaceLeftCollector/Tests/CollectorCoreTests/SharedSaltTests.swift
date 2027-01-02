@testable import PaceLeftKit
@testable import CollectorCore
import Foundation
import Testing

/// iCloud in memory, shared by the Macs of one test. Creating a record that exists is refused, as
/// CloudKit does with `.ifServerRecordUnchanged`.
private actor FakeCloud: CompanionCloud {
    enum Call: Equatable { case upload(String), delete(String), names, readSalt, createSalt }

    private(set) var calls: [Call] = []
    private(set) var payloads: [String: CompanionPayload] = [:]
    private(set) var salt: Data?
    private var failing: Set<String> = []
    private var beforeCreate: (@Sendable () async -> Void)?
    private var afterUpload: (@Sendable () async -> Void)?
    private var readers = 0
    private var gate: [CheckedContinuation<Void, Never>] = []

    init(salt: Data? = nil) { self.salt = salt }

    func fail(_ operations: String...) { failing = Set(operations) }
    func onCreate(_ body: @escaping @Sendable () async -> Void) { beforeCreate = body }
    func onUpload(_ body: @escaping @Sendable () async -> Void) { afterUpload = body }
    func setSalt(_ new: Data?) { salt = new }
    func clearCalls() { calls = [] }
    func put(_ payload: CompanionPayload) { payloads[Self.name(payload)] = payload }
    /// The first `count` salt reads answer together, so that all of them find the same.
    func holdReads(_ count: Int) { readers = count }

    private static func name(_ p: CompanionPayload) -> String { CompanionRecordName.usage(p.source.deviceId, p.provider, p.source.account?.id) }
    private func check(_ operation: String) throws(CompanionSyncError) { if failing.contains(operation) { throw .unavailable } }

    func upload(_ payload: CompanionPayload) async throws(CompanionSyncError) -> Bool {
        calls.append(.upload(Self.name(payload)))
        try check("upload")
        let next = payloads[Self.name(payload)].map { payload.update(of: $0) } ?? payload
        if let next { payloads[Self.name(payload)] = next }
        if let hook = afterUpload { afterUpload = nil; await hook() }
        return next != nil
    }

    func recordNames() async throws(CompanionSyncError) -> [String] {
        calls.append(.names)
        try check("names")
        return payloads.keys.sorted() + (salt == nil ? [] : [SharedSalt.recordName])
    }

    func deleteRecords(_ names: [String]) async throws(CompanionSyncError) {
        calls += names.map(Call.delete)
        try check("delete")
        for name in names {
            payloads[name] = nil
            if name == SharedSalt.recordName { salt = nil }
        }
    }

    func readSalt() async throws(CompanionSyncError) -> Data? {
        calls.append(.readSalt)
        try check("readSalt")
        let found = salt
        if readers > 0 {
            readers -= 1
            if readers == 0 { gate.forEach { $0.resume() }; gate = [] } else { await withCheckedContinuation { gate.append($0) } }
        }
        return found
    }

    func createSalt(_ new: Data) async throws(CompanionSyncError) -> Bool {
        calls.append(.createSalt)
        if let hook = beforeCreate { beforeCreate = nil; await hook() }
        try check("createSalt")
        guard salt == nil else { return false }
        salt = new
        return true
    }
}

private func person(_ email: String, org: String = "org-1") -> AccountIdentity {
    AccountIdentity.claudeAuthStatus(Data(#"{"loggedIn":true,"email":"\#(email)","orgId":"\#(org)"}"#.utf8))!
}

private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
private let otherSalt = Data(repeating: 9, count: 32)

/// One Mac: its folder, its settings and its place in iCloud.
@MainActor
private final class Mac {
    let store: ObservationStore
    let defaults: UserDefaults
    let device = UUID()
    let cloud: FakeCloud
    var now = t0
    var saltChanges = 0
    private(set) var phone: PhoneSync!

    init(_ cloud: FakeCloud) {
        self.cloud = cloud
        store = ObservationStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("paceleft-\(UUID().uuidString)"))
        defaults = UserDefaults(suiteName: "paceleft-tests-\(UUID().uuidString)")!
        relaunch()
    }

    /// A new run of the app: only files and settings are left.
    func relaunch() {
        phone = PhoneSync(cloud: cloud, store: store, defaults: defaults,
                          source: { [device] in MacSource(deviceId: device, deviceName: "Mac") }, now: { [unowned self] in now })
        phone.onSaltChange = { [unowned self] in saltChanges += 1 }
    }

    /// Reads the account as a collector does, and returns its slot.
    @discardableResult
    func observe(_ who: AccountIdentity, used: Double = 10, after: TimeInterval = 0) throws -> String {
        try record(store.account(who), used: used, after: after)
    }

    @discardableResult
    func record(_ account: MacAccount?, used: Double = 10, after: TimeInterval = 0) throws -> String {
        let window = UsageWindow(id: "claude.five_hour", label: "5h", kind: .shortTerm, scope: "all", durationSeconds: 18_000,
                                 usedPercent: used, remainingPercent: 100 - used, resetsAt: nil, isPrimary: true)
        let snapshot = UsageSnapshot(provider: .claude, accountId: account?.id ?? "local", plan: nil, source: .external,
                                     fetchedAt: t0.addingTimeInterval(after), windows: [window])
        try store.record(snapshot, origin: .cliUsage)
        return ObservationStore.slot(snapshot)
    }

    func record(_ slot: String) -> String { "\(device.uuidString).\(slot)" }
    func id(_ slot: String) -> String { String(slot.dropFirst("claude.".count)) }

    /// Sending one account under this Mac's own salt, in an iCloud without a shared one yet; then
    /// another Mac's salt is there. Returns the old slot.
    func sendThenMeetOtherSalt(_ who: AccountIdentity) async throws -> String {
        let old = try observe(who)
        phone.setSent(old, true)
        await phone.sendIfNeeded()
        await cloud.setSalt(otherSalt)
        await cloud.clearCalls()
        relaunch()
        return old
    }
}

@MainActor
@Suite("Shared salt")
struct SharedSaltTests {
    private let ann = person("ann@x.example")

    @Test func theFirstMacSharesItsOwnSaltAndKeepsItsIds() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        let slot = try mac.observe(ann)
        let salt = try mac.store.localSalt()
        mac.phone.setSent(slot, true)
        await mac.phone.sendIfNeeded()
        #expect(mac.phone.state == .idle)
        #expect(await cloud.salt == salt)
        #expect(await cloud.calls == [.readSalt, .createSalt, .upload(mac.record(slot))])
        #expect(await cloud.payloads[mac.record(slot)]?.previousAccountIds == nil)

        // Later runs change nothing: same id, no move, no backup.
        mac.relaunch()
        #expect(try mac.observe(ann, used: 20, after: 60) == slot)
        await mac.phone.sendIfNeeded()
        #expect(mac.phone.sendItems == [slot] && mac.saltChanges == 0)
        #expect(await cloud.payloads.keys.sorted() == [mac.record(slot)])
        #expect(!FileManager.default.fileExists(atPath: mac.store.movesURL.path))
        #expect(!FileManager.default.fileExists(atPath: mac.store.directory.appendingPathComponent("backups").path))
    }

    @Test func aMacWithoutASaltMakesOneOnlyIfThereIsNone() async throws {
        // Only values of an unknown account, so nothing was hashed yet.
        let cloud = FakeCloud(), first = Mac(cloud)
        first.phone.setSent(try first.record(nil), true)
        await first.phone.sendIfNeeded()
        let made = try #require(await cloud.salt)
        #expect(made.count == 32)
        #expect(try first.store.localSalt() == made)

        let second = Mac(cloud)
        second.phone.setSent(try second.record(nil), true)
        await second.phone.sendIfNeeded()
        #expect(try second.store.localSalt() == made)
        #expect(!FileManager.default.fileExists(atPath: second.store.movesURL.path)) // nothing to move from
    }

    @Test func anotherMacTakesTheSharedSaltAndGetsTheSameId() async throws {
        let cloud = FakeCloud(), mini = Mac(cloud), air = Mac(cloud)
        let shared = try mini.observe(ann)
        mini.phone.setSent(shared, true)
        await mini.phone.sendIfNeeded()

        let old = try air.observe(ann, after: 5)
        #expect(old != shared)
        air.phone.setSent(old, true)
        await air.phone.sendIfNeeded()
        #expect(air.saltChanges == 1)
        #expect(await cloud.payloads.keys.sorted() == [mini.record(shared)]) // nothing under the old id
        #expect(try air.observe(ann, after: 10) == shared)
        await air.phone.sendIfNeeded()
        #expect(await cloud.payloads.keys.sorted() == [mini.record(shared), air.record(shared)].sorted())
        // The iPhone sees one account from two Macs.
        let feeds = MacDirectory(Array(await cloud.payloads.values)).feeds
        #expect(feeds.count == 1 && feeds.first?.macs.count == 2)
    }

    @Test func whenTwoMacsStartAtOnceOneWinsAndNothingIsOverwritten() async throws {
        let cloud = FakeCloud(), macs = [Mac(cloud), Mac(cloud)]
        let salts = try macs.map { try $0.store.localSalt() }
        for mac in macs { mac.phone.setSent(try mac.observe(ann), true) }
        await cloud.holdReads(2) // both find no salt
        async let a: Void = macs[0].phone.sendIfNeeded()
        async let b: Void = macs[1].phone.sendIfNeeded()
        _ = await (a, b)
        #expect(await cloud.calls.filter { $0 == .createSalt }.count == 2)
        let winner = try #require(await cloud.salt)
        #expect(salts.contains(winner))
        #expect(try macs.allSatisfy { try $0.store.localSalt() == winner })
        #expect(macs.map(\.saltChanges).sorted() == [0, 1])
        #expect(try macs[0].observe(ann, after: 1) == macs[1].observe(ann, after: 1))
    }

    @Test func aSaltSavedBetweenReadAndCreateIsTaken() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        mac.phone.setSent(try mac.observe(ann), true)
        await cloud.onCreate { await cloud.setSalt(otherSalt) }
        await mac.phone.sendIfNeeded()
        #expect(await cloud.salt == otherSalt)
        #expect(try mac.store.localSalt() == otherSalt)
    }

    @Test(arguments: ["readSalt", "createSalt"])
    func aNetworkErrorNeverMakesOrChangesASalt(_ operation: String) async throws {
        let cloud = FakeCloud(salt: operation == "readSalt" ? otherSalt : nil), mac = Mac(cloud)
        let slot = try mac.observe(ann), salt = try mac.store.localSalt()
        mac.phone.setSent(slot, true)
        await cloud.fail(operation)
        await mac.phone.sendIfNeeded()
        #expect(mac.phone.state == .failed(SafeError(code: .network)))
        #expect(try mac.store.localSalt() == salt)
        #expect(await cloud.calls == (operation == "readSalt" ? [.readSalt] : [.readSalt, .createSalt]))
        #expect(mac.phone.sendItems == [slot])

        // Waits, then tries again.
        await cloud.fail()
        await mac.phone.sendIfNeeded()
        #expect(mac.phone.state != .idle)
        mac.now += 301
        await mac.phone.sendIfNeeded()
        #expect(mac.phone.state == .idle)
        #expect(try mac.store.localSalt() == (operation == "readSalt" ? otherSalt : salt))
    }

    @Test func iCloudIsNotTouchedWhileNothingIsSent() async throws {
        let cloud = FakeCloud(salt: otherSalt), mac = Mac(cloud)
        let slot = try mac.observe(ann), salt = try mac.store.localSalt()
        await mac.phone.sendIfNeeded()
        mac.now += 7200
        await mac.phone.sendIfNeeded()
        #expect(await cloud.calls.isEmpty)
        #expect(try mac.store.localSalt() == salt)
        #expect(try mac.observe(ann, after: 1) == slot)

        // Turning the last account off deletes its record and leaves the salt alone.
        mac.phone.setSent(slot, false)
        await mac.phone.sendIfNeeded()
        #expect(await cloud.calls == [.delete(mac.record(slot))])
    }

    @Test func anUnreadableSaltFileIsNotReplaced() throws {
        let mac = Mac(FakeCloud())
        try mac.observe(ann)
        let salt = try Data(contentsOf: mac.store.saltURL)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: mac.store.saltURL.path)
        #expect(mac.store.account(ann) == nil)
        #expect(throws: (any Error).self) { try mac.store.adoptSalt(otherSalt) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mac.store.saltURL.path)
        #expect(try Data(contentsOf: mac.store.saltURL) == salt)
    }
}

@MainActor
@Suite("Moving to the shared salt")
struct AccountMoveTests {
    private let ann = person("ann@x.example")

    @Test func theSwitchFollowsAndTheOldRecordGoesOnlyAfterTheNewOne() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        let old = try await mac.sendThenMeetOtherSalt(ann)
        try mac.observe(ann, used: 20, after: 60)
        await mac.phone.sendIfNeeded()
        #expect(mac.saltChanges == 1 && mac.phone.sendItems == [old])
        #expect(await cloud.payloads.keys.sorted() == [mac.record(old)])

        let new = try mac.observe(ann, used: 30, after: 120)
        #expect(new != old)
        await mac.phone.sendIfNeeded()
        #expect(mac.phone.sendItems == [new] && mac.phone.removals.isEmpty)
        #expect(mac.defaults.stringArray(forKey: "sendItems") == [new])
        #expect(await cloud.calls == [.readSalt, .upload(mac.record(new)), .delete(mac.record(old))])
        let payload = try #require(await cloud.payloads[mac.record(new)])
        #expect(payload.previousAccountIds == [mac.id(old)] && payload.schemaVersion == 1)
        #expect(try CompanionPayload.decode(payload.encoded(), now: mac.now.addingTimeInterval(600)).previousAccountIds == [mac.id(old)])

        // Later values keep naming the old id: the iPhone may have been off.
        try mac.observe(ann, used: 40, after: 180)
        mac.relaunch()
        await mac.phone.sendIfNeeded()
        #expect(await cloud.payloads[mac.record(new)]?.previousAccountIds == [mac.id(old)])
        #expect(await cloud.payloads.count == 1)
    }

    @Test func localValuesMoveAndHistoryIsNotRewritten() async throws {
        let mac = Mac(FakeCloud())
        let old = try await mac.sendThenMeetOtherSalt(ann)
        let before = try Data(contentsOf: mac.store.historyURL)
        #expect(try mac.store.adoptSalt(otherSalt))
        let account = try #require(mac.store.account(ann)), new = "claude.\(account.id)"

        let latest = try mac.store.loadLatest()
        #expect(latest.keys.sorted() == [new] && latest[new]?.accountId == account.id)
        #expect(mac.store.origin(slot: new) == .cliUsage && mac.store.origin(slot: old) == nil)
        #expect(mac.store.account(of: try #require(latest[new])) == account && account.label == "a***@x.example")
        #expect(try !String(contentsOf: mac.store.latestURL, encoding: .utf8).contains(mac.id(old)))
        #expect(try !String(contentsOf: mac.store.accountsURL, encoding: .utf8).contains(mac.id(old)))
        #expect(try mac.store.history().map(\.accountId) == [account.id])
        #expect(try Data(contentsOf: mac.store.historyURL) == before)
    }

    @Test func everythingIsBackedUpFirst() async throws {
        let mac = Mac(FakeCloud())
        let old = try await mac.sendThenMeetOtherSalt(ann)
        let salt = try mac.store.localSalt(), latest = try Data(contentsOf: mac.store.latestURL)
        #expect(try mac.store.adoptSalt(otherSalt, backingUp: ["send-state.json": Data("x".utf8)]))
        let backups = mac.store.directory.appendingPathComponent("backups")
        let names = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        #expect(names.count == 1)
        let folder = backups.appendingPathComponent(try #require(names.first))
        #expect(try Data(contentsOf: folder.appendingPathComponent("account-salt")) == salt)
        #expect(try Data(contentsOf: folder.appendingPathComponent("latest.json")) == latest)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path))
            == ["account-salt", "latest.json", "latest-origin.json", "accounts.json", "observations.jsonl", "send-state.json"])
        #expect(try mac.store.adoptSalt(otherSalt) == false) // again: nothing to do, no second backup
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 1)
        #expect(try mac.store.loadLatest().keys.sorted() == [old]) // until the account is observed
    }

    @Test func withoutABackupNothingChanges() throws {
        let mac = Mac(FakeCloud())
        try mac.observe(ann)
        let salt = try mac.store.localSalt()
        try Data().write(to: mac.store.directory.appendingPathComponent("backups")) // a file in its place
        #expect(throws: (any Error).self) { try mac.store.adoptSalt(otherSalt) }
        #expect(try mac.store.localSalt() == salt)
        #expect(!FileManager.default.fileExists(atPath: mac.store.movesURL.path))
    }

    @Test func aFailedUploadKeepsTheOldRecord() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        let old = try await mac.sendThenMeetOtherSalt(ann)
        _ = try mac.store.adoptSalt(otherSalt)
        let new = try mac.observe(ann, after: 60)
        await cloud.fail("upload")
        await mac.phone.sendIfNeeded()
        #expect(mac.phone.sendItems == [new] && mac.phone.removals == [old])
        #expect(await cloud.payloads.keys.sorted() == [mac.record(old)])

        // Quit and opened again: still not deleted, until an upload succeeds.
        mac.relaunch()
        await mac.phone.sendIfNeeded()
        #expect(await cloud.payloads.keys.sorted() == [mac.record(old)])
        #expect(await !cloud.calls.contains(.delete(mac.record(old))))
        await cloud.fail()
        mac.now += 301
        await mac.phone.sendIfNeeded()
        #expect(await cloud.payloads.keys.sorted() == [mac.record(new)])
        #expect(mac.phone.removals.isEmpty)
    }

    @Test func aFailedDeleteIsTriedAgain() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        let old = try await mac.sendThenMeetOtherSalt(ann)
        _ = try mac.store.adoptSalt(otherSalt)
        let new = try mac.observe(ann, after: 60)
        await cloud.fail("delete")
        await mac.phone.sendIfNeeded()
        #expect(await cloud.payloads.keys.sorted() == [mac.record(new), mac.record(old)].sorted())
        await cloud.fail()
        mac.relaunch()
        await mac.phone.sendIfNeeded()
        #expect(await cloud.payloads.keys.sorted() == [mac.record(new)])
        #expect(await cloud.payloads[mac.record(new)]?.previousAccountIds == [mac.id(old)])
    }

    /// Puts files back to how they were before a step, as if the app had quit before it.
    @Test(arguments: ["account-salt", "latest.json", "latest-origin.json", "accounts.json", "switches"])
    func aRunCutShortIsFinishedByTheNext(_ unwritten: String) async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        let old = try await mac.sendThenMeetOtherSalt(ann)
        let url = mac.store.directory.appendingPathComponent(unwritten)
        let before = try? Data(contentsOf: url)
        _ = try mac.store.adoptSalt(otherSalt)
        if unwritten == "account-salt" {
            // Quit after the moves file, before the salt: still the old salt and the old id.
            try before?.write(to: url)
            #expect(try mac.observe(ann, after: 30) == old)
            #expect(try mac.store.adoptSalt(otherSalt))
        }
        let new = "claude.\(try #require(mac.store.account(ann)).id)"
        if unwritten == "switches" {
            mac.defaults.set([old], forKey: "sendItems") // the old slot was queued, the switch not yet moved
            mac.defaults.set([old], forKey: "sendItemRemovals")
        } else if unwritten != "account-salt" {
            try before?.write(to: url)
        }
        #expect(new != old)
        #expect(try mac.store.loadLatest().keys.sorted() == [new])
        #expect(mac.store.account(of: try #require(try mac.store.latest(.claude)))?.label == "a***@x.example")

        for _ in 0..<2 {
            mac.relaunch()
            try mac.observe(ann, used: 50, after: 60)
            await mac.phone.sendIfNeeded()
            #expect(mac.phone.sendItems == [new] && mac.phone.removals.isEmpty)
            #expect(await cloud.payloads.keys.sorted() == [mac.record(new)])
            #expect(await cloud.payloads[mac.record(new)]?.previousAccountIds == [mac.id(old)])
            #expect(try mac.store.loadLatest().keys.sorted() == [new])
            #expect(mac.store.origin(slot: new) == .cliUsage)
            #expect(Set(try mac.store.history().map(\.accountId)) == [mac.id(new)])
        }
    }

    @Test func anObservationCaughtInTheChangeIsNotFiledUnderTheOldId() async throws {
        let mac = Mac(FakeCloud())
        let stale = try #require(mac.store.account(ann)) // told with the old salt, recorded after the change
        try mac.record(stale)
        _ = try mac.store.adoptSalt(otherSalt)
        try mac.record(stale, used: 77, after: 30)
        #expect(try mac.store.latest(.claude)?.windows.first?.usedPercent == 10) // not among the latest values
        #expect(try mac.store.history().count == 2)

        // Once the account is observed, its history follows, and a late writer lands on the new id.
        let new = try mac.observe(ann, used: 80, after: 60)
        try mac.record(stale, used: 90, after: 90)
        #expect(try mac.store.loadLatest().keys.sorted() == [new])
        #expect(try mac.store.latest(.claude)?.windows.first?.usedPercent == 90)
        #expect(Set(try mac.store.history().map(\.accountId)) == [mac.id(new)])
    }

    @Test func aNewAccountCaughtInTheChangeIsNotLost() throws {
        let mac = Mac(FakeCloud())
        let stale = try #require(mac.store.account(ann))
        _ = try mac.store.adoptSalt(otherSalt)
        try mac.record(stale)
        #expect(try mac.store.loadLatest().isEmpty)
        let new = try mac.observe(ann, after: 60)
        #expect(try mac.store.history().map(\.accountId) == [mac.id(new), mac.id(new)])
    }

    @Test func theCachedClaudeAccountDoesNotOutliveTheSalt() async throws {
        let mac = Mac(FakeCloud())
        try FileManager.default.createDirectory(at: mac.store.directory, withIntermediateDirectories: true)
        let script = mac.store.directory.appendingPathComponent("claude")
        try Data("#!/bin/sh\necho '{\"loggedIn\":true,\"email\":\"ann@x.example\",\"orgId\":\"org-1\"}'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        func current() async -> String? { await ClaudeCLIAccount.current(claudePath: script.path, store: mac.store, environment: [:], now: t0)?.id }
        let old = await current()
        _ = try mac.store.adoptSalt(otherSalt)
        let new = await current() // within the minute the answer is reused
        #expect(old != nil && new != old && new == mac.store.account(ann)?.id)
    }

    @Test func accountsWithTheSameLabelStayApartAndUnseenOnesStay() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        let alex = person("alex@x.example"), alan = person("alan@x.example"), gone = person("gone@x.example")
        let olds = try [alex, alan, gone].map { try mac.observe($0) }
        #expect(mac.store.account(alex)?.label == mac.store.account(alan)?.label)
        for slot in olds { mac.phone.setSent(slot, true) }
        await mac.phone.sendIfNeeded()
        await cloud.setSalt(otherSalt)
        _ = try mac.store.adoptSalt(otherSalt)

        let new = try mac.observe(alex, after: 60)
        #expect(try mac.store.loadLatest().keys.sorted() == [new, olds[1], olds[2]].sorted())
        let other = try mac.observe(alan, after: 60)
        #expect(new != other)
        mac.relaunch()
        await mac.phone.sendIfNeeded()
        // The account that isn't signed in any more keeps its id, values, label, switch and record.
        #expect(try mac.store.loadLatest().keys.sorted() == [new, other, olds[2]].sorted())
        #expect(mac.phone.sendItems == [new, other, olds[2]])
        #expect(await cloud.payloads.keys.sorted() == [new, other, olds[2]].map(mac.record).sorted())
        #expect(await cloud.payloads[mac.record(new)]?.previousAccountIds == [mac.id(olds[0])])
        #expect(await cloud.payloads[mac.record(other)]?.previousAccountIds == [mac.id(olds[1])])
        #expect(await cloud.payloads[mac.record(olds[2])]?.source.account?.label == "go***@x.example")
        #expect(try mac.store.history().filter { $0.accountId == mac.id(olds[2]) }.count == 1)
    }

    @Test func anAccountOfAnotherSaltWaitsALittleThenIsSentAnyway() async throws {
        let cloud = FakeCloud(salt: otherSalt), mac = Mac(cloud)
        let old = try mac.observe(ann)
        mac.phone.setSent(old, true)
        await mac.phone.sendIfNeeded()
        #expect(await cloud.payloads.isEmpty)
        mac.now += 121 // signed out meanwhile, say
        await mac.phone.sendIfNeeded()
        #expect(await cloud.payloads.keys.sorted() == [mac.record(old)])
    }

    @Test func anAccountMovedWhileItIsSentIsSentAgainUnderItsNewId() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        let old = try mac.observe(ann)
        mac.phone.setSent(old, true)
        let store = mac.store, ann = ann
        await cloud.onUpload {
            _ = try? store.adoptSalt(otherSalt)
            _ = store.account(ann)
        }
        await mac.phone.sendIfNeeded()
        let new = "claude.\(try #require(mac.store.account(ann)).id)"
        #expect(mac.phone.sendItems == [new] && mac.phone.removals.isEmpty)
        #expect(await cloud.payloads.keys.sorted() == [mac.record(new)])
        #expect(await cloud.calls.suffix(2) == [.upload(mac.record(new)), .delete(mac.record(old))])
    }

    @Test func anAccountTurnedOffAfterItMovedLeavesNothingBehind() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        _ = try await mac.sendThenMeetOtherSalt(ann)
        _ = try mac.store.adoptSalt(otherSalt)
        let new = try mac.observe(ann, after: 60)
        await cloud.fail("upload")
        await mac.phone.sendIfNeeded()
        await cloud.fail()
        mac.phone.setSent(new, false)
        await mac.phone.sendIfNeeded()
        #expect(await cloud.payloads.isEmpty)
        #expect(mac.phone.sendItems.isEmpty && mac.phone.removals.isEmpty)
    }

    @Test func turningOffByTheOldSlotTurnsTheMovedAccountOff() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        let old = try await mac.sendThenMeetOtherSalt(ann)
        _ = try mac.store.adoptSalt(otherSalt)
        try mac.observe(ann, after: 60) // by the status line; the panel still shows the old slot
        mac.phone.setSent(old, false)
        await mac.phone.sendIfNeeded()
        #expect(mac.phone.sendItems.isEmpty && mac.phone.removals.isEmpty)
        #expect(await cloud.payloads.isEmpty)
    }

    @Test func aSaltThatComesBackTakesTheAccountBack() async throws {
        let mac = Mac(FakeCloud())
        let first = try mac.observe(ann), salt = try mac.store.localSalt()
        _ = try mac.store.adoptSalt(otherSalt)
        let second = try mac.observe(ann, after: 60)
        _ = try mac.store.adoptSalt(salt)
        #expect(try mac.observe(ann, after: 120) == first)
        #expect(try mac.store.loadLatest().keys.sorted() == [first])
        #expect(Set(try mac.store.history().map(\.accountId)) == [mac.id(first)])
        #expect(mac.store.readMoves().previous(.claude, mac.id(first)) == [mac.id(second)])
    }
}

@MainActor
@Suite("Delete from iCloud")
struct DeleteFromICloudTests {
    private let ann = person("ann@x.example")

    @Test func theSaltStaysWhileAnotherMacHasDataAndGoesWithTheLast() async throws {
        let cloud = FakeCloud(), mini = Mac(cloud), air = Mac(cloud)
        for mac in [mini, air] {
            mac.phone.setSent(try mac.observe(ann), true)
            await mac.phone.sendIfNeeded()
            try mac.observe(ann, after: 60)
            await mac.phone.sendIfNeeded()
        }
        #expect(await cloud.payloads.count == 2)
        let salt = await cloud.salt

        try await mini.phone.deleteAll()
        #expect(await cloud.payloads.keys.allSatisfy { $0.hasPrefix(air.device.uuidString) })
        #expect(await cloud.payloads.count == 1)
        #expect(await cloud.salt == salt)
        #expect(mini.phone.sendItems.isEmpty && mini.phone.removals.isEmpty)

        // The salt record itself isn't another Mac's data.
        try await air.phone.deleteAll()
        #expect(await cloud.payloads.isEmpty)
        #expect(await cloud.salt == nil)

        // Sending again shares the same salt again, so ids stay.
        let slot = try mini.observe(ann, after: 120)
        mini.phone.setSent(slot, true)
        await mini.phone.sendIfNeeded()
        #expect(await cloud.salt == salt)
        #expect(await cloud.payloads.keys.sorted() == [mini.record(slot)])
    }

    @Test func theSaltStaysWhenDeletingFails() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        mac.phone.setSent(try mac.observe(ann), true)
        await mac.phone.sendIfNeeded()
        await cloud.fail("delete")
        await #expect(throws: CompanionSyncError.unavailable) { try await mac.phone.deleteAll() }
        #expect(await cloud.salt != nil)
        #expect(await !cloud.calls.contains(.delete(SharedSalt.recordName)))
    }

    @Test func anUploadInProgressDoesNotSurviveTheDelete() async throws {
        let cloud = FakeCloud(), mac = Mac(cloud)
        mac.phone.setSent(try mac.observe(ann), true)
        let phone = mac.phone!
        let deleted = Task { @MainActor in
            while await !cloud.calls.contains(.createSalt) { await Task.yield() }
            try await phone.deleteAll()
        }
        await phone.sendIfNeeded()
        try await deleted.value
        #expect(await cloud.payloads.isEmpty)
        #expect(await cloud.salt == nil)
    }
}
