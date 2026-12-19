import Foundation

// The normalized form every provider's usage is turned into.

public enum Provider: String, Codable, CaseIterable, Sendable, Comparable {
    case claude, codex, grok

    /// Fixed dashboard order.
    public static func < (lhs: Provider, rhs: Provider) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .grok: "Grok"
        }
    }

    public var product: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .grok: "Grok Build"
        }
    }
}

public enum WindowKind: String, Codable, Sendable {
    case shortTerm = "short_term"
    case weekly
    case monthly
    case other
}

public enum DataSource: String, Codable, Sendable {
    /// Read on this Mac through the provider's own CLI.
    case external
    /// Observed by a Mac and received through the user's iCloud private database.
    case companion
}

public enum FetchStatus: String, Codable, Sendable {
    case ok
    case error
}

public enum ErrorCode: String, Codable, Sendable {
    case network = "NETWORK"
    case iCloudAccount = "ICLOUD_ACCOUNT"
    /// A Mac that fed this card removed its values from iCloud (it stopped sending).
    case sourceStopped = "SOURCE_STOPPED"
    case `internal` = "INTERNAL"
}

/// Why the last attempt failed. Only a fixed code is stored, so the text follows the current
/// language and never holds anything a server returned.
public struct SafeError: Codable, Hashable, Sendable {
    public var code: ErrorCode

    public init(code: ErrorCode) { self.code = code }

    public var message: String {
        switch code {
        case .network: L("iCloud isn't available right now. Will try again later.", "지금은 iCloud를 쓸 수 없습니다. 나중에 다시 시도합니다.")
        case .iCloudAccount: L("Sign in to iCloud to receive usage from your Mac.", "Mac 사용량을 받으려면 iCloud에 로그인하세요.")
        case .sourceStopped: L("Your Mac stopped sending. These are the last values it sent.",
                               "Mac이 보내기를 멈췄습니다. 마지막으로 받은 값입니다.")
        case .internal: L("An unknown error occurred.", "알 수 없는 오류가 발생했습니다.")
        }
    }
}

public struct UsageWindow: Codable, Hashable, Sendable {
    /// Stable id, e.g. "codex.short.all". Never translated.
    public var id: String
    /// Source-backed label.
    public var label: String
    public var kind: WindowKind
    /// "all" or a model name.
    public var scope: String
    public var durationSeconds: Int?
    /// 0…100
    public var usedPercent: Double?
    /// 0…100
    public var remainingPercent: Double?
    public var resetsAt: Date?
    /// At most one per kind per provider/account.
    public var isPrimary: Bool
    /// Share of another window's pool. Never summed with it or shown as a separate meter.
    public var isDetail: Bool

    public init(
        id: String, label: String, kind: WindowKind, scope: String,
        durationSeconds: Int?, usedPercent: Double?, remainingPercent: Double?,
        resetsAt: Date?, isPrimary: Bool, isDetail: Bool = false
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.scope = scope
        self.durationSeconds = durationSeconds
        self.usedPercent = usedPercent
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.isPrimary = isPrimary
        self.isDetail = isDetail
    }
}

public struct UsageSnapshot: Codable, Hashable, Sendable, Identifiable {
    /// Opaque observation id. Groups all windows of one successful fetch.
    public var id: UUID
    public var provider: Provider
    /// Opaque local account id (never derived from an email).
    public var accountId: String
    public var product: String
    public var plan: String?
    public var source: DataSource
    /// Completion time of the successful observation.
    public var fetchedAt: Date
    /// Provider-stated freshness of the measurement, when it reports one.
    public var sourceUpdatedAt: Date?
    public var windows: [UsageWindow]

    public init(
        id: UUID = UUID(), provider: Provider, accountId: String, product: String? = nil,
        plan: String?, source: DataSource, fetchedAt: Date,
        sourceUpdatedAt: Date? = nil, windows: [UsageWindow]
    ) {
        self.id = id
        self.provider = provider
        self.accountId = accountId
        self.product = product ?? provider.product
        self.plan = plan
        self.source = source
        self.fetchedAt = fetchedAt
        self.sourceUpdatedAt = sourceUpdatedAt
        self.windows = windows
    }

    /// Primary window of a kind (non-detail).
    public func primary(_ kind: WindowKind) -> UsageWindow? {
        windows.first { $0.kind == kind && $0.isPrimary && !$0.isDetail }
    }

    /// Representative long-term window: weekly, else monthly.
    public var primaryLongTerm: UsageWindow? { primary(.weekly) ?? primary(.monthly) }
}

public struct ProviderState: Codable, Hashable, Sendable {
    public var provider: Provider
    /// Connection (account slot) this state belongs to.
    public var connectionId: String
    /// Unique across providers: "claude:<id>".
    public var connectionKey: String { Connection.key(provider, connectionId) }
    public var accountId: String
    /// Latest outcome, not age.
    public var status: FetchStatus
    public var lastAttemptAt: Date?
    public var lastSuccessAt: Date?
    public var freshForSeconds: Int
    /// Last successful snapshot (kept across failures).
    public var snapshot: UsageSnapshot?
    public var error: SafeError?

    public init(
        provider: Provider, accountId: String, status: FetchStatus,
        lastAttemptAt: Date? = nil, lastSuccessAt: Date? = nil,
        freshForSeconds: Int = 900, snapshot: UsageSnapshot? = nil, error: SafeError? = nil,
        connectionId: String
    ) {
        self.provider = provider
        self.connectionId = connectionId
        self.accountId = accountId
        self.status = status
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessAt = lastSuccessAt
        self.freshForSeconds = freshForSeconds
        self.snapshot = snapshot
        self.error = error
    }
}

/// App Group cache file (`snapshot-v2.json`).
public struct SnapshotEnvelope: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var generatedAt: Date
    public var providers: [ProviderState]

    public init(schemaVersion: Int = SnapshotEnvelope.currentSchemaVersion, generatedAt: Date, providers: [ProviderState]) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.providers = providers
    }

    /// First state of a provider (single-account callers and tests).
    public func state(for provider: Provider) -> ProviderState? {
        providers.first { $0.provider == provider }
    }

    public func state(key: String) -> ProviderState? {
        providers.first { $0.connectionKey == key }
    }
}
