import Foundation

/// What one provider shows in a widget, computed for a specific moment (the timeline entry date).
/// Built only from the App Group cache: no network, no credentials, no identifiers beyond the provider.
public struct WidgetProviderSummary: Sendable, Equatable {
    public let provider: Provider
    /// Connection this row belongs to (one provider may have several accounts).
    public let connectionId: String
    /// User label of the account ("Work"), nil when none.
    public var alias: String?
    /// Representative long-term window (weekly, else monthly); falls back to the short window
    /// with its real label when no long-term window exists.
    public let headline: UsageWindow?
    public let short: UsageWindow?
    public let long: UsageWindow?
    public let freshness: FreshnessLevel
    public let resetPending: Bool
    /// Short status for the widget, nil when fresh and healthy.
    public let status: String?
    public let lastSuccessAt: Date?

    public init(provider: Provider, connectionId: String, headline: UsageWindow?, short: UsageWindow?, long: UsageWindow?,
                freshness: FreshnessLevel, resetPending: Bool, status: String?, lastSuccessAt: Date?) {
        self.provider = provider
        self.connectionId = connectionId
        self.headline = headline
        self.short = short
        self.long = long
        self.freshness = freshness
        self.resetPending = resetPending
        self.status = status
        self.lastSuccessAt = lastSuccessAt
    }

    /// Row identity: "claude:<id>".
    public var key: String { Connection.key(provider, connectionId) }

    /// "Claude · Work" or "Claude".
    public var title: String { alias.map { "\(provider.displayName) · \($0)" } ?? provider.displayName }

    public var headlineLabel: String {
        headline.map(UsagePresentation.kindLabel) ?? UsagePresentation.missing
    }
}

public enum WidgetContent {
    /// WidgetKit kind of the overview widget; the app asks it to reload after a new cache write.
    public static let overviewKind = "PaceLeftOverview"
    public static let maxRows = 4

    /// Connected accounts in dashboard order. Never invents values: an account without a successful
    /// snapshot is listed with nil windows so the widget shows "—".
    ///
    /// With a connection list, only listed connections that are visible in the widget are shown
    /// (a removed connection never appears even if the cache still has it); without one, every
    /// cached state is shown.
    ///
    /// `selectedKeys` is a widget's own account choice (`Connection.key`s, in the order picked). When
    /// non-empty it replaces the app's "show in widget" setting; keys of removed accounts are skipped, and
    /// those of accounts merged into another one (`map`) show that one.
    public static func summaries(_ envelope: SnapshotEnvelope?, connections: [Connection]? = nil,
                                 selectedKeys: [String]? = nil, map: ConnectionMap = ConnectionMap(),
                                 now: Date) -> [WidgetProviderSummary] {
        guard let envelope else { return [] }
        let connected = envelope.providers
        if let selectedKeys, !selectedKeys.isEmpty {
            let byKey = Dictionary(connected.map { ($0.connectionKey, $0) }, uniquingKeysWith: { a, _ in a })
            let known = connections.map { Dictionary($0.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }) }
            var seen: Set<String> = []
            let listed = Set(known.map { Array($0.keys) } ?? Array(byKey.keys))
            return selectedKeys
                .map { map.resolve($0, known: listed) }
                .filter { seen.insert($0).inserted }
                .compactMap { key -> WidgetProviderSummary? in
                    // With a connection list, a key that is no longer listed was disconnected.
                    if let known, known[key] == nil { return nil }
                    guard let state = byKey[key] else { return nil }
                    var s = summary(state, now: now)
                    s.alias = known?[key]?.alias
                    return s
                }
                .prefix(maxRows)
                .map { $0 }
        }
        guard let connections else {
            return connected
                .sorted { $0.connectionKey < $1.connectionKey }
                .prefix(maxRows)
                .map { summary($0, now: now) }
        }
        let byKey = Dictionary(connected.map { ($0.connectionKey, $0) }, uniquingKeysWith: { a, _ in a })
        return connections.ordered()
            .filter(\.showInWidget)
            .compactMap { c -> WidgetProviderSummary? in
                guard let state = byKey[c.key] else { return nil }
                var s = summary(state, now: now)
                s.alias = c.alias
                return s
            }
            .prefix(maxRows)
            .map { $0 }
    }

    static func summary(_ state: ProviderState, now: Date) -> WidgetProviderSummary {
        let snap = state.snapshot
        let short = snap?.primary(.shortTerm)
        let long = snap?.primaryLongTerm
        let f = FreshnessEvaluator.evaluate(state, now: now)
        let headline = long ?? short
        let pending = headline.flatMap { h in f.windows.first { $0.windowId == h.id }?.resetPending } ?? false
        return WidgetProviderSummary(
            provider: state.provider, connectionId: state.connectionId, headline: headline, short: short, long: long,
            freshness: f.level, resetPending: pending, status: widgetStatus(state, freshness: f),
            lastSuccessAt: state.lastSuccessAt)
    }

    /// Status text of an account that is only stale (no error).
    public static var staleStatus: String { L("Stale", "오래됨") }

    static func widgetStatus(_ state: ProviderState, freshness: ProviderFreshness) -> String? {
        switch state.status {
        case .error where state.error?.code == .sourceStopped: return L("Mac stopped", "Mac 중단")
        case .error: return L("Error", "오류")
        case .ok: return freshness.level == .fresh ? nil : staleStatus
        }
    }
}

/// When the widget's displayed *state* changes without new data: a provider turning stale, or a
/// reset time passing ("Reset pending"). Values never change between entries.
public enum WidgetTimelinePlanner {
    public static let reloadInterval: TimeInterval = 30 * 60
    public static let horizon: TimeInterval = 6 * 3600
    public static let maxEntries = 24

    public static func entryDates(_ envelope: SnapshotEnvelope?, now: Date) -> [Date] {
        var dates: Set<Date> = [now]
        for state in envelope?.providers ?? [] {
            guard let snap = state.snapshot else { continue }
            let staleAt = snap.fetchedAt.addingTimeInterval(TimeInterval(state.freshForSeconds) + 1)
            dates.insert(staleAt)
            for w in snap.windows where w.isPrimary {
                if let r = w.resetsAt { dates.insert(r.addingTimeInterval(1)) }
            }
        }
        // Minute-level relative texts ("Resets in 2h 13m") also drift; refresh them every 15 minutes.
        var t = now
        while t < now.addingTimeInterval(horizon) {
            t = t.addingTimeInterval(15 * 60)
            dates.insert(t)
        }
        return Array(dates.filter { $0 >= now && $0 <= now.addingTimeInterval(horizon) }.sorted().prefix(maxEntries))
    }

    public static func reloadDate(now: Date) -> Date { now.addingTimeInterval(reloadInterval) }
}

/// `paceleft://dashboard`, `paceleft://provider/<id>`, `paceleft://account/<provider>/<connection id>`.
/// Anything else falls back to the dashboard.
public enum DeepLink: Equatable, Sendable {
    case dashboard
    case provider(Provider)
    case connection(Provider, String)

    public static let scheme = "paceleft"

    public init(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { self = .dashboard; return }
        let host = url.host?.lowercased()
        let parts = url.pathComponents.filter { $0 != "/" }
        if host == "provider", parts.count == 1, let p = Provider(rawValue: parts[0].lowercased()) {
            self = .provider(p)
        } else if host == "account", parts.count == 2, let p = Provider(rawValue: parts[0].lowercased()),
                  Connection.isValidId(parts[1]) {
            self = .connection(p, parts[1])
        } else {
            self = .dashboard
        }
    }

    public var url: URL {
        switch self {
        case .dashboard: URL(string: "paceleft://dashboard")!
        case .provider(let p): URL(string: "paceleft://provider/\(p.rawValue)")!
        case .connection(let p, let id): URL(string: "paceleft://account/\(p.rawValue)/\(id)")!
        }
    }
}
