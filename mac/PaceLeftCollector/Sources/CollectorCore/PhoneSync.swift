import PaceLeftKit
import Foundation
import Observation

/// Sends the accounts the user turned on to the iPhone, through their iCloud. Touches iCloud only while
/// an account is on, or to delete what was sent.
///
/// Before the first upload, and every hour after, it makes sure this Mac hashes accounts with the salt
/// shared by all the user's Macs. If that changes the salt, each account gets a new id the next time it
/// is observed. Its switch follows; the record under the old id is deleted only after the one under the
/// new id, which names the old id for the iPhone, was uploaded.
@MainActor
@Observable
public final class PhoneSync {
    public enum State: Equatable, Sendable {
        case idle
        case sending
        case failed(SafeError)
    }

    static let sendItemsKey = "sendItems"
    static let removalsKey = "sendItemRemovals"
    static let saltCheckInterval: TimeInterval = 3600
    /// After the salt changed, how long values still under an old id wait for their account to be
    /// observed again, instead of being sent under an id that is about to go.
    static let moveWait: TimeInterval = 120

    public private(set) var state: State = .idle
    /// Accounts (`ObservationStore.slot`) whose values go to the iPhone. Chosen one by one; new ones start off.
    public private(set) var sendItems: Set<String> {
        didSet { defaults.set(sendItems.sorted(), forKey: Self.sendItemsKey) }
    }
    /// Accounts to delete from iCloud: turned off, or moved to a new id. Kept until they are deleted.
    private(set) var removals: Set<String> {
        didSet { defaults.set(removals.sorted(), forKey: Self.removalsKey) }
    }
    /// When each account's latest observation was last written to iCloud.
    public private(set) var lastSent: [String: Date] = [:]

    /// What is in iCloud for an account, as far as this run of the app knows.
    private struct Sent: Equatable {
        var observation: UUID
        var previousIds: [String]
    }
    private var sent: [String: Sent] = [:]
    private var retryAfter = Date.distantPast
    private var saltCheckedAt: Date?
    private var waitForMovesUntil = Date.distantPast
    private var pass: Task<Void, Never>?
    private var deleting = false

    private let cloud: any CompanionCloud
    private let store: ObservationStore
    private let defaults: UserDefaults
    private let source: @MainActor () -> MacSource
    private let now: @MainActor () -> Date
    /// Called after this Mac took another Mac's salt: read every account again, so that they move now.
    @ObservationIgnored public var onSaltChange: @MainActor () -> Void = {}

    public init(cloud: any CompanionCloud, store: ObservationStore, defaults: UserDefaults = .standard,
                source: @escaping @MainActor () -> MacSource, now: @escaping @MainActor () -> Date = { Date() }) {
        self.cloud = cloud
        self.store = store
        self.defaults = defaults
        self.source = source
        self.now = now
        sendItems = Set(defaults.stringArray(forKey: Self.sendItemsKey) ?? [])
        removals = Set(defaults.stringArray(forKey: Self.removalsKey) ?? [])
    }

    /// Turning an account off also takes its value out of iCloud, so the iPhone can tell it stopped.
    public func setSent(_ slot: String, _ on: Bool) {
        // The account may have moved since the caller last read the store.
        followMoves()
        let slot = store.movedSlots()[slot] ?? slot
        sent[slot] = nil
        lastSent[slot] = nil
        if on {
            sendItems.insert(slot)
            removals.remove(slot)
            saltCheckedAt = nil
        } else {
            removals.insert(slot)
            sendItems.remove(slot)
        }
        retryAfter = .distantPast
    }

    /// Writes observations that changed since the last send, for accounts that are on, and deletes
    /// those turned off. Only plan, windows, observation time and the masked account leave the Mac
    /// (`CompanionPayload`), plus the shared salt. A failure waits 5 minutes before trying again.
    public func sendIfNeeded() async {
        followMoves()
        guard state != .sending, !deleting, now() >= retryAfter else { return }
        guard nextToSend() != nil || nextRemoval() != nil else { return }
        state = .sending
        let pass = Task { await run() }
        self.pass = pass
        await pass.value
    }

    /// Deletes everything this Mac stored in iCloud and turns every account off, so nothing is
    /// uploaded again. The shared salt goes too unless another Mac has data there.
    public func deleteAll() async throws(CompanionSyncError) {
        guard !deleting else { return }
        deleting = true
        defer { deleting = false }
        sendItems = []
        // What is being uploaded right now must not land after the delete.
        await pass?.value
        sent = [:]
        lastSent = [:]
        saltCheckedAt = nil
        try await cloud.deleteAll(device: source().deviceId)
        removals = []
    }

    // MARK: One pass

    private func run() async {
        do {
            // What to do is looked up again each time: a switch may change, or an account move, while
            // something is being sent.
            try await deleteRemovals()
            while nextToSend() != nil {
                if saltCheckedAt.map({ now().timeIntervalSince($0) >= Self.saltCheckInterval }) ?? true {
                    try await shareSalt()
                    continue
                }
                guard let (slot, snapshot) = nextToSend() else { break }
                try await send(slot, snapshot)
            }
            try await deleteRemovals()
            state = .idle
        } catch {
            retryAfter = now().addingTimeInterval(300)
            state = .failed((error as? CompanionSyncError)?.safeError ?? SafeError(code: .internal))
        }
    }

    private func shareSalt() async throws {
        let store = store
        let salt = try await cloud.sharedSalt { try store.localSalt() }
        let switches = try JSONEncoder().encode([Self.sendItemsKey: sendItems.sorted(), Self.removalsKey: removals.sorted()])
        let changed = try store.adoptSalt(salt, backingUp: ["send-state.json": switches], now: now())
        saltCheckedAt = now()
        if changed {
            waitForMovesUntil = now().addingTimeInterval(Self.moveWait)
            onSaltChange()
        }
    }

    private func send(_ slot: String, _ snapshot: UsageSnapshot) async throws {
        var source = source()
        source.account = store.account(of: snapshot)
        let previous = previousIds(snapshot)
        try await cloud.upload(CompanionPayload(snapshot, source: source, previousAccountIds: previous.isEmpty ? nil : previous))
        followMoves()
        guard sendItems.contains(slot) else {
            removals.insert(slot) // turned off or moved meanwhile
            return
        }
        sent[slot] = Sent(observation: snapshot.id, previousIds: previous)
        lastSent[slot] = now()
    }

    private func nextToSend() -> (slot: String, snapshot: UsageSnapshot)? {
        guard !sendItems.isEmpty else { return nil }
        let moves = store.readMoves(), waiting = now() < waitForMovesUntil
        let latest = (try? store.loadLatest()) ?? [:]
        return sendItems.sorted().lazy.compactMap { slot in latest[slot].map { (slot, $0) } }.first { slot, snapshot in
            !snapshot.windows.isEmpty && !(waiting && moves.isStale(snapshot.provider, snapshot.accountId))
                && self.sent[slot] != Sent(observation: snapshot.id, previousIds: moves.previous(snapshot.provider, snapshot.accountId))
        }
    }

    private func previousIds(_ snapshot: UsageSnapshot) -> [String] {
        store.readMoves().previous(snapshot.provider, snapshot.accountId)
    }

    /// A moved account's old record stays until the one that replaces it is in iCloud: deleted earlier,
    /// the iPhone would show the account as stopped.
    private func nextRemoval() -> String? {
        guard !removals.isEmpty else { return nil }
        let moved = store.movedSlots()
        return removals.sorted().first { slot in
            guard let new = moved[slot], sendItems.contains(new) else { return true }
            guard let sent = sent[new], let (provider, id) = Self.parts(new), let id else { return false }
            return sent.previousIds == store.readMoves().previous(provider, id)
        }
    }

    private func deleteRemovals() async throws {
        while let slot = nextRemoval() {
            if let (provider, id) = Self.parts(slot) {
                try await cloud.delete(device: source().deviceId, provider: provider, accountId: id)
            }
            sent[slot] = nil // turned on again meanwhile: send it again
            removals.remove(slot)
        }
    }

    /// Switches of accounts that have a new id go to the new id. Their old slot is left to delete: it
    /// names the record in iCloud. Repeating this changes nothing.
    private func followMoves() {
        guard !sendItems.isEmpty else { return }
        let moved = store.movedSlots().filter { sendItems.contains($0.key) }
        guard !moved.isEmpty else { return }
        // In this order: cut short in between, the old slot is still on and is handled again.
        removals.formUnion(moved.keys)
        sendItems = sendItems.subtracting(moved.keys).union(moved.values)
        removals.subtract(moved.values)
        for slot in moved.keys {
            sent[slot] = nil
            lastSent[slot] = nil
        }
    }

    /// "claude.<hash>" → its provider and account id; nil id for an unknown account.
    private static func parts(_ slot: String) -> (Provider, String?)? {
        let parts = slot.split(separator: ".", maxSplits: 1).map(String.init)
        return parts.first.flatMap(Provider.init(rawValue:)).map { ($0, parts.count > 1 ? parts[1] : nil) }
    }
}
