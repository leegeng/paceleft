import Foundation

/// A Mac running PaceLeft (a random id made on that Mac and the name the user gave it) and the
/// account there whose values these are.
public struct MacSource: Codable, Hashable, Sendable {
    public static let maxNameLength = 64
    public var deviceId: UUID
    public var deviceName: String
    /// nil when the Mac couldn't tell the account.
    public var account: MacAccount?

    public init(deviceId: UUID, deviceName: String, account: MacAccount? = nil) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.account = account
    }

    /// The same account of one provider, on whichever Mac. Where the account is unknown, the same Mac:
    /// two Macs' unknown accounts are never taken for one.
    public func isSameSource(as other: MacSource) -> Bool {
        switch (account?.id, other.account?.id) {
        case let (a?, b?): a == b
        case (nil, nil): deviceId == other.deviceId
        default: false
        }
    }
}

/// One account shown on this device: a provider's account as the Macs observe it. Several may exist
/// per provider (e.g. work / personal). Holds no secret: the alias is a user-chosen label, at first
/// the masked account name the Mac sent.
public struct Connection: Codable, Hashable, Sendable, Identifiable {
    public static let maxAliasLength = 24

    public var id: String
    public var provider: Provider
    /// User label such as "Work" or "Personal". nil shows the provider name alone.
    public var alias: String?
    public var createdAt: Date
    public var showInWidget: Bool
    /// The account whose values this connection shows, and the Mac it was turned on with. Other Macs
    /// with the same account feed it too.
    public var source: MacSource

    /// Labelled with the account (else the Mac's name) until the user renames it.
    public init(provider: Provider, source: MacSource, createdAt: Date = Date()) {
        id = UUID().uuidString
        self.provider = provider
        alias = Connection.cleanAlias(source.account?.label ?? source.deviceName)
        self.createdAt = createdAt
        showInWidget = true
        self.source = source
    }

    /// Whether the alias is still one given automatically. Cleared by the user (nil) is a choice too.
    var hasDefaultAlias: Bool {
        guard let alias else { return false }
        return alias == Connection.cleanAlias(source.account?.label) || alias == Connection.cleanAlias(source.deviceName)
    }

    /// Unique across providers: "claude:<id>".
    public var key: String { Connection.key(provider, id) }

    public static func key(_ provider: Provider, _ id: String) -> String { "\(provider.rawValue):\(id)" }

    /// "Claude · Work", or "Claude" without an alias.
    public var displayName: String {
        guard let alias else { return provider.displayName }
        return "\(provider.displayName) · \(alias)"
    }

    /// Trimmed, single-line, bounded; empty becomes nil.
    public static func cleanAlias(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let line = raw.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        return String(line.prefix(maxAliasLength))
    }

    /// Ids are generated UUIDs; deep links accept nothing else.
    public static func isValidId(_ id: String) -> Bool { UUID(uuidString: id) != nil }
}

extension Array where Element == Connection {
    /// Dashboard / widget order: provider order, then oldest first.
    public func ordered() -> [Connection] {
        sorted { a, b in
            if a.provider != b.provider { return a.provider < b.provider }
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.id < b.id
        }
    }
}

/// Registry of connections (`<AppGroup>/connections-v1.json`). Written only by the app; the widget
/// reads it for labels and widget visibility. No credentials are stored here.
public struct ConnectionStore: Sendable {
    public static let fileName = "connections-v1.json"
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent(Self.fileName)
    }

    public static func appGroup(_ identifier: String) -> ConnectionStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier).map(ConnectionStore.init)
    }

    private struct File: Codable {
        var version = 1
        var connections: [Connection]
    }

    /// nil when the file does not exist yet.
    public func readIfPresent() -> [Connection]? {
        guard let data = try? Data(contentsOf: fileURL),
              let file = try? JSONCoding.decoder().decode(File.self, from: data) else { return nil }
        return file.connections.ordered()
    }

    public func all() -> [Connection] { readIfPresent() ?? [] }

    public func save(_ connections: [Connection]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONCoding.encoder().encode(File(connections: connections.ordered()))
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Read, change and save in one go: the UI and a migration may both change the list.
    private static let lock = NSLock()

    @discardableResult
    public func update(_ change: ([Connection]) throws -> [Connection]) throws -> [Connection] {
        try Self.lock.withLock {
            let list = try change(all()).ordered()
            try save(list)
            return list
        }
    }

    @discardableResult
    public func upsert(_ connection: Connection) throws -> [Connection] {
        try update { $0.filter { $0.key != connection.key } + [connection] }
    }

    /// Saves a changed connection, unless it was removed or merged into another one meanwhile.
    @discardableResult
    public func replace(_ connection: Connection) throws -> [Connection] {
        try update { $0.map { $0.key == connection.key ? connection : $0 } }
    }

    @discardableResult
    public func remove(key: String) throws -> [Connection] {
        try update { $0.filter { $0.key != key } }
    }
}
