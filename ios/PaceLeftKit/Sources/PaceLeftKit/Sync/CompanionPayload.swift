import Foundation

/// What the Mac app sends to the user's other devices for one account.
///
/// Holds quota values only: plan name, windows (percentages, reset times) and when the Mac
/// observed them, plus which Mac (a random id made on it and the name the user gave it) and which
/// account (a salted hash and a masked email), so the iPhone can keep accounts
/// apart and let the user choose what to receive. Never credentials, provider account ids, full
/// email addresses, prompts, transcripts, paths or raw payloads. Stored encrypted in the user's iCloud
/// private database.
public struct CompanionPayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    /// Larger payloads are refused on both sides.
    public static let maxEncodedBytes = 16 * 1024
    static let maxWindows = 16
    public static let maxPreviousAccountIds = 16

    public var schemaVersion: Int
    public var source: MacSource
    public var provider: Provider
    /// The Mac's observation id: the same observation is recorded once in history.
    public var observationId: UUID
    public var plan: String?
    /// When the Mac observed these values (not when they were uploaded or received).
    public var observedAt: Date
    public var windows: [UsageWindow]
    /// Ids this Mac used for the same account before. Optional within schema 1: older Macs don't send
    /// it and older iPhones ignore it.
    public var previousAccountIds: [String]?

    public init(source: MacSource, provider: Provider, observationId: UUID, plan: String?, observedAt: Date,
                windows: [UsageWindow], previousAccountIds: [String]? = nil) {
        schemaVersion = Self.currentSchemaVersion
        self.source = source
        self.provider = provider
        self.observationId = observationId
        self.plan = plan
        self.observedAt = observedAt
        self.windows = windows
        self.previousAccountIds = previousAccountIds
    }

    public init(_ snapshot: UsageSnapshot, source: MacSource, previousAccountIds: [String]? = nil) {
        self.init(source: source, provider: snapshot.provider, observationId: snapshot.id, plan: snapshot.plan,
                  observedAt: snapshot.fetchedAt, windows: snapshot.windows, previousAccountIds: previousAccountIds)
    }

    /// What to write over `stored`, the same Mac's record for the same account; nil when it already
    /// says everything. The newer values stay, and always name the account's earlier ids.
    func update(of stored: CompanionPayload) -> CompanionPayload? {
        var next = stored.observedAt >= observedAt ? stored : self
        next.previousAccountIds = previousAccountIds ?? stored.previousAccountIds
        return next == stored ? nil : next
    }

    /// The snapshot this device stores, under its own local account id.
    public func snapshot(accountId: String) -> UsageSnapshot {
        UsageSnapshot(id: observationId, provider: provider, accountId: accountId, plan: plan,
                      source: .companion, fetchedAt: observedAt, windows: windows)
    }

    public enum DecodeError: Error, Equatable, Sendable {
        case tooLarge
        case malformed
        case unsupportedSchema(Int)
        case invalid(String)
    }

    public func encoded() throws -> Data {
        let data = try Self.encoder.encode(self)
        guard data.count <= Self.maxEncodedBytes else { throw DecodeError.tooLarge }
        return data
    }

    /// Decodes and checks a payload from another device. `expected` is the provider the record
    /// is filed under; a payload claiming another provider is refused.
    public static func decode(_ data: Data, expected: Provider? = nil, now: Date = Date()) throws -> CompanionPayload {
        guard data.count <= maxEncodedBytes else { throw DecodeError.tooLarge }
        struct Header: Decodable { var schemaVersion: Int }
        guard let header = try? decoder.decode(Header.self, from: data) else { throw DecodeError.malformed }
        guard header.schemaVersion == currentSchemaVersion else { throw DecodeError.unsupportedSchema(header.schemaVersion) }
        guard let payload = try? decoder.decode(CompanionPayload.self, from: data) else { throw DecodeError.malformed }
        try payload.validate(expected: expected, now: now)
        return payload
    }

    func validate(expected: Provider?, now: Date) throws {
        if let expected, expected != provider { throw DecodeError.invalid("provider") }
        // A little clock skew between devices is normal; far-future times are not.
        guard observedAt <= now.addingTimeInterval(600) else { throw DecodeError.invalid("observedAt") }
        guard !windows.isEmpty, windows.count <= Self.maxWindows else { throw DecodeError.invalid("windows") }
        for w in windows {
            for value in [w.usedPercent, w.remainingPercent].compactMap({ $0 }) {
                guard value.isFinite, (0...100).contains(value) else { throw DecodeError.invalid("percent") }
            }
            guard w.id.hasPrefix(provider.rawValue + "."), w.id.count <= 80, w.label.count <= 80 else {
                throw DecodeError.invalid("window id")
            }
        }
        if let plan, plan.count > 40 { throw DecodeError.invalid("plan") }
        let name = source.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, source.deviceName.count <= MacSource.maxNameLength else { throw DecodeError.invalid("deviceName") }
        if let account = source.account {
            guard MacAccount.isValidId(account.id), (account.label?.count ?? 0) <= MacAccount.maxLabelLength else {
                throw DecodeError.invalid("account")
            }
        }
        if let previousAccountIds {
            guard source.account != nil, previousAccountIds.count <= Self.maxPreviousAccountIds,
                  previousAccountIds.allSatisfy(MacAccount.isValidId) else { throw DecodeError.invalid("previousAccountIds") }
        }
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()
}

/// Why the companion values couldn't be read or sent. Fixed cases only; no CloudKit text.
public enum CompanionSyncError: Error, Equatable, Sendable {
    /// No iCloud account, or iCloud Drive / the app's iCloud access is off.
    case noAccount
    /// Offline, throttled or a temporary service problem.
    case unavailable
    /// The build has no iCloud container configured.
    case notConfigured
    /// Anything else, with CloudKit's numeric code only.
    case failed(code: Int)

    public var safeError: SafeError {
        switch self {
        case .noAccount, .notConfigured: SafeError(code: .iCloudAccount)
        case .unavailable: SafeError(code: .network)
        case .failed: SafeError(code: .internal)
        }
    }
}

/// Where companion values come from on a receiving device. The CloudKit store implements it;
/// tests use an in-memory one.
public protocol CompanionSource: Sendable {
    /// The latest payload of every Mac and provider. Records that fail to decode are left out.
    func fetchAll() async throws(CompanionSyncError) -> [CompanionPayload]
}
