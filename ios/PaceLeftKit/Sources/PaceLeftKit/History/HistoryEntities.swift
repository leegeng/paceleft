import Foundation
import SwiftData

// Canonical local history.
// Stores quota observations only: never raw payloads, headers, credentials, prompts or emails.
// Enums are stored as raw strings so unknown future values never crash decoding.

@Model
public final class AccountEntity {
    /// Local UUID string. Used as `accountId` everywhere else.
    @Attribute(.unique) public var id: String
    public var provider: String
    /// Display alias, e.g. "codex-1".
    public var alias: String
    public var plan: String?
    public var createdAt: Date
    /// Active while a connection uses this account.
    public var isActive: Bool
    /// Connection this account belongs to.
    public var connectionId: String

    public init(id: String = UUID().uuidString, provider: String, alias: String, plan: String? = nil,
                createdAt: Date, isActive: Bool = true, connectionId: String) {
        self.connectionId = connectionId
        self.id = id
        self.provider = provider
        self.alias = alias
        self.plan = plan
        self.createdAt = createdAt
        self.isActive = isActive
    }
}

@Model
public final class RefreshEventEntity {
    /// = observationId. Retrying the same id is idempotent.
    @Attribute(.unique) public var id: UUID
    public var accountId: String
    public var provider: String
    public var attemptedAt: Date
    public var observedAt: Date?
    public var status: String
    public var errorCode: String?
    public var source: String

    public init(id: UUID, accountId: String, provider: String, attemptedAt: Date, observedAt: Date?,
                status: String, errorCode: String?, source: String) {
        self.id = id
        self.accountId = accountId
        self.provider = provider
        self.attemptedAt = attemptedAt
        self.observedAt = observedAt
        self.status = status
        self.errorCode = errorCode
        self.source = source
    }
}

@Model
public final class QuotaObservationEntity {
    /// "<observationId>|<metricId>": enforces (observationId, metricId) uniqueness on iOS 17
    /// (`#Unique`/`#Index` need iOS 18).
    @Attribute(.unique) public var key: String
    public var observationId: UUID
    public var accountId: String
    public var provider: String
    public var metricId: String
    /// Window order within its observation (display order is the provider's order).
    public var position: Int
    public var label: String
    public var kind: String
    public var scope: String
    public var isPrimary: Bool
    public var isDetail: Bool
    public var observedAt: Date
    public var sourceUpdatedAt: Date?
    public var windowDurationSeconds: Int?
    public var resetAt: Date?
    public var usedPercent: Double?
    public var remainingPercent: Double?
    public var plan: String?
    public var quotaDefinitionVersion: Int
    /// What the definition version is derived from (kind, scope, duration, plan, detail flag).
    public var definitionFingerprint: String

    init(observationId: UUID, accountId: String, provider: String, window: UsageWindow, position: Int, plan: String?,
         observedAt: Date, sourceUpdatedAt: Date?, version: Int, fingerprint: String) {
        key = "\(observationId.uuidString)|\(window.id)"
        self.observationId = observationId
        self.accountId = accountId
        self.provider = provider
        metricId = window.id
        self.position = position
        label = window.label
        kind = window.kind.rawValue
        scope = window.scope
        isPrimary = window.isPrimary
        isDetail = window.isDetail
        self.observedAt = observedAt
        self.sourceUpdatedAt = sourceUpdatedAt
        windowDurationSeconds = window.durationSeconds
        resetAt = window.resetsAt
        usedPercent = window.usedPercent
        remainingPercent = window.remainingPercent
        self.plan = plan
        quotaDefinitionVersion = version
        definitionFingerprint = fingerprint
    }
}

/// Sendable value copy of one observation.
public struct QuotaObservation: Sendable, Hashable {
    public let observationId: UUID
    public let accountId: String
    public let provider: Provider?
    public let metricId: String
    public let kind: WindowKind?
    public let scope: String
    public let isDetail: Bool
    public let observedAt: Date
    public let sourceUpdatedAt: Date?
    public let windowDurationSeconds: Int?
    public let resetAt: Date?
    public let usedPercent: Double?
    public let remainingPercent: Double?
    public let quotaDefinitionVersion: Int

    init(_ e: QuotaObservationEntity) {
        observationId = e.observationId
        accountId = e.accountId
        provider = Provider(rawValue: e.provider)
        metricId = e.metricId
        kind = WindowKind(rawValue: e.kind)
        scope = e.scope
        isDetail = e.isDetail
        observedAt = e.observedAt
        sourceUpdatedAt = e.sourceUpdatedAt
        windowDurationSeconds = e.windowDurationSeconds
        resetAt = e.resetAt
        usedPercent = e.usedPercent
        remainingPercent = e.remainingPercent
        quotaDefinitionVersion = e.quotaDefinitionVersion
    }
}

public enum HistorySchema {
    public static let models: [any PersistentModel.Type] = [
        AccountEntity.self, RefreshEventEntity.self, QuotaObservationEntity.self,
    ]

    /// On-disk store in the App Group (app only; the widget never opens it).
    /// Never synced: with an iCloud entitlement SwiftData would otherwise mirror history to
    /// CloudKit automatically (and refuse to open this schema). Only `CompanionCloudStore` uses iCloud.
    public static func container(url: URL) throws -> ModelContainer {
        try ModelContainer(for: Schema(models), configurations: configuration(url: url))
    }

    static func configuration(url: URL) -> ModelConfiguration {
        ModelConfiguration(url: url, cloudKitDatabase: .none)
    }

    public static func inMemoryContainer() throws -> ModelContainer {
        try ModelContainer(for: Schema(models), configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }
}
