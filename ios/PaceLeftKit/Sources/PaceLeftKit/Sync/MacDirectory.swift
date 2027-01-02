import Foundation

/// When one Mac last reported an account.
public struct MacReport: Sendable, Hashable, Identifiable {
    public var deviceId: UUID
    public var deviceName: String
    public var observedAt: Date
    public var id: UUID { deviceId }

    public init(deviceId: UUID, deviceName: String, observedAt: Date) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.observedAt = observedAt
    }
}

/// One account as the Macs last reported it. An unknown account has exactly one Mac.
public struct MacFeed: Sendable, Hashable, Identifiable {
    public var provider: Provider
    /// The Mac that reported last.
    public var source: MacSource
    /// When it observed its values.
    public var observedAt: Date
    public var plan: String?
    /// Every Mac with a record for this account, newest first.
    public var macs: [MacReport]

    public init(provider: Provider, source: MacSource, observedAt: Date, plan: String? = nil, macs: [MacReport]? = nil) {
        self.provider = provider
        self.source = source
        self.observedAt = observedAt
        self.plan = plan
        self.macs = macs ?? [MacReport(deviceId: source.deviceId, deviceName: source.deviceName, observedAt: observedAt)]
    }

    /// Stays the same while the newest Mac changes.
    public var id: String { "\(provider.rawValue)|\(source.account.map { "account:\($0.id)" } ?? "mac:\(source.deviceId.uuidString)")" }
}

/// Everything iCloud returned in one read, grouped by account. The app and the widget both choose
/// values through this, so they always follow the same rule (`MacSource.isSameSource`).
///
/// A Mac whose account ids changed lists its earlier ids in `previousAccountIds`. Payloads and sources
/// still using an earlier id of that Mac are treated as having the current one.
public struct MacDirectory: Sendable {
    private struct MacAccountId: Hashable {
        var deviceId: UUID
        var provider: Provider
        var accountId: String
    }

    /// Newest first, under current account ids.
    private let payloads: [CompanionPayload]
    /// An earlier account id on one Mac → the payload that says which account it is now.
    private let renamed: [MacAccountId: CompanionPayload]

    public init(_ received: [CompanionPayload]) {
        let sorted = received.sorted {
            $0.observedAt != $1.observedAt ? $0.observedAt > $1.observedAt
                : $0.source.deviceId.uuidString < $1.source.deviceId.uuidString
        }
        var current: [MacAccountId: CompanionPayload] = [:]
        for p in sorted {
            guard let id = p.source.account?.id else { continue }
            let key = MacAccountId(deviceId: p.source.deviceId, provider: p.provider, accountId: id)
            if current[key] == nil { current[key] = p }
        }
        var renamed: [MacAccountId: CompanionPayload] = [:]
        for p in sorted {
            guard let id = p.source.account?.id else { continue }
            for old in p.previousAccountIds ?? [] where old != id {
                let key = MacAccountId(deviceId: p.source.deviceId, provider: p.provider, accountId: old)
                // An id the Mac used again later is not an earlier one. Two records naming each other
                // at the same moment say nothing.
                if let used = current[key], used.observedAt > p.observedAt
                    || (used.observedAt == p.observedAt && used.previousAccountIds?.contains(id) == true) { continue }
                if renamed[key] == nil { renamed[key] = p }
            }
        }
        self.renamed = renamed
        payloads = sorted.map { p in
            var p = p
            p.source = Self.resolve(p.provider, p.source, renamed)
            return p
        }
    }

    /// The source under its current account id. Unchanged when no Mac says it was renamed.
    public func resolve(_ provider: Provider, _ source: MacSource) -> MacSource { Self.resolve(provider, source, renamed) }

    private static func resolve(_ provider: Provider, _ source: MacSource, _ renamed: [MacAccountId: CompanionPayload]) -> MacSource {
        var source = source
        var seen = Set([source.account?.id].compactMap { $0 })
        while let account = source.account,
              let next = renamed[MacAccountId(deviceId: source.deviceId, provider: provider, accountId: account.id)]?.source.account,
              seen.insert(next.id).inserted {
            source.account = MacAccount(id: next.id, label: account.label ?? next.label)
        }
        return source
    }

    /// The latest values of a source from any Mac that reports it; nil when none does.
    public func newest(_ provider: Provider, _ source: MacSource) -> CompanionPayload? {
        let source = resolve(provider, source)
        return payloads.first { $0.provider == provider && $0.source.isSameSource(as: source) }
    }

    /// One entry per account, or per Mac where the account is unknown.
    public var feeds: [MacFeed] {
        var feeds: [MacFeed] = []
        for p in payloads {
            let report = MacReport(deviceId: p.source.deviceId, deviceName: p.source.deviceName, observedAt: p.observedAt)
            if let i = feeds.firstIndex(where: { $0.provider == p.provider && $0.source.isSameSource(as: p.source) }) {
                // A Mac may have left a record under an earlier id: only its newest counts.
                if !feeds[i].macs.contains(where: { $0.deviceId == report.deviceId }) { feeds[i].macs.append(report) }
            } else {
                feeds.append(MacFeed(provider: p.provider, source: p.source, observedAt: p.observedAt, plan: p.plan, macs: [report]))
            }
        }
        // Never by which Mac is newest: rows would jump around as Macs take turns.
        func order(_ f: MacFeed) -> (String, String, String, String) {
            (f.provider.rawValue, f.source.account?.label ?? "", f.macs.map(\.deviceName).min() ?? "", f.id)
        }
        return feeds.sorted { order($0) < order($1) }
    }
}
