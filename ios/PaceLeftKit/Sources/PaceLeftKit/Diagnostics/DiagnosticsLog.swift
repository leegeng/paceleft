import Foundation

/// What started a refresh. Used only for local diagnostics.
public enum RefreshTrigger: String, Codable, Sendable, CaseIterable {
    case launch       // app start or foreground entry
    case poll         // ~5 min foreground polling
    case manual       // pull to refresh / button
    case background   // BGAppRefreshTask
    case widget       // refresh button on the widget
}

/// One local diagnostic record. Holds no credential, header, response body, account id or usage
/// value — only what happened, when, and a fixed error code. Never leaves the device unless the
/// user copies the text report.
public struct DiagnosticEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case fetch              // values for one account were read, or failed to be
        case backgroundTask     // BGAppRefreshTask body ran
        case backgroundExpired  // BG task cancelled by the system before finishing
    }

    public var at: Date
    public var kind: Kind
    public var provider: Provider?
    public var trigger: RefreshTrigger?
    public var status: FetchStatus?
    public var errorCode: ErrorCode?
    /// iCloud was read, but the Mac's value was already old. nil in events from older versions.
    public var oldValue: Bool?

    public init(at: Date, kind: Kind, provider: Provider? = nil, trigger: RefreshTrigger? = nil,
                status: FetchStatus? = nil, errorCode: ErrorCode? = nil, oldValue: Bool? = nil) {
        self.at = at
        self.kind = kind
        self.provider = provider
        self.trigger = trigger
        self.status = status
        self.errorCode = errorCode
        self.oldValue = oldValue
    }
}

/// Bounded JSON ring buffer of diagnostic events (App Group, so BG runs are recorded too).
public actor DiagnosticsLog {
    public static let maxEvents = 3000
    public nonisolated let fileURL: URL
    private var cached: [DiagnosticEvent]?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func inDirectory(_ directory: URL) -> DiagnosticsLog {
        DiagnosticsLog(fileURL: directory.appendingPathComponent("diagnostics-v1.json"))
    }

    public func append(_ event: DiagnosticEvent) {
        var events = load()
        events.append(event)
        if events.count > Self.maxEvents { events.removeFirst(events.count - Self.maxEvents) }
        save(events)
    }

    public func events(since: Date? = nil) -> [DiagnosticEvent] {
        let all = load()
        guard let since else { return all }
        return all.filter { $0.at >= since }
    }

    public func clear() {
        cached = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func load() -> [DiagnosticEvent] {
        if let cached { return cached }
        guard let data = try? Data(contentsOf: fileURL),
              let events = try? Self.decoder.decode([DiagnosticEvent].self, from: data) else { return [] }
        cached = events
        return events
    }

    private func save(_ events: [DiagnosticEvent]) {
        cached = events
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Self.encoder.encode(events) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// Counts over a time window, to see how often refreshes really run.
public struct DiagnosticsSummary: Equatable, Sendable {
    public struct ProviderCounts: Equatable, Sendable {
        public var attempts = 0
        /// iCloud reads that worked, whatever the age of the value.
        public var ok = 0
        /// Those of `ok` that only found an old value: the Mac hadn't sent a newer one.
        public var old = 0
        public var network = 0
        public var stopped = 0
        public var otherErrors = 0
        public var lastOk: Date?
        public var byTrigger: [RefreshTrigger: Int] = [:]
    }

    public var since: Date
    public var now: Date
    public var providers: [Provider: ProviderCounts]
    public var backgroundRuns: Int
    public var backgroundExpired: Int
    public var lastBackgroundRun: Date?
    /// Largest gap between background runs in the window (nil with fewer than two).
    public var longestBackgroundGap: TimeInterval?

    public static func make(_ events: [DiagnosticEvent], now: Date, window: TimeInterval = 48 * 3600) -> DiagnosticsSummary {
        let since = now.addingTimeInterval(-window)
        let recent = events.filter { $0.at >= since && $0.at <= now }
        var providers: [Provider: ProviderCounts] = [:]
        var bgTimes: [Date] = []
        var expired = 0
        for e in recent {
            switch e.kind {
            case .backgroundTask: bgTimes.append(e.at); continue
            case .backgroundExpired: expired += 1; continue
            default: break
            }
            guard let p = e.provider else { continue }
            var c = providers[p] ?? ProviderCounts()
            switch e.kind {
            case .fetch:
                c.attempts += 1
                if let t = e.trigger { c.byTrigger[t, default: 0] += 1 }
                switch (e.status, e.errorCode) {
                case (.ok?, _):
                    c.ok += 1
                    if e.oldValue == true { c.old += 1 }
                    c.lastOk = max(c.lastOk ?? .distantPast, e.at)
                case (_, .network?): c.network += 1
                case (_, .sourceStopped?): c.stopped += 1
                default: c.otherErrors += 1
                }
            case .backgroundTask, .backgroundExpired: break
            }
            providers[p] = c
        }
        bgTimes.sort()
        let gaps = zip(bgTimes.dropFirst(), bgTimes).map { $0.timeIntervalSince($1) }
        return DiagnosticsSummary(since: since, now: now, providers: providers, backgroundRuns: bgTimes.count,
                                  backgroundExpired: expired, lastBackgroundRun: bgTimes.last,
                                  longestBackgroundGap: gaps.max())
    }

    /// Plain-text report the user may copy. Contains counts and times only — no secrets, account
    /// ids or usage values.
    public func report() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        func d(_ date: Date?) -> String { date.map { f.string(from: $0) } ?? "-" }
        var lines = [L("PaceLeft diagnostics (\(d(since)) ~ \(d(now)))", "PaceLeft 진단 (\(d(since)) ~ \(d(now)))"),
                     L("Background runs \(backgroundRuns), expired \(backgroundExpired), last \(d(lastBackgroundRun))",
                       "백그라운드 실행 \(backgroundRuns)회, 시간 초과 \(backgroundExpired)회, 마지막 \(d(lastBackgroundRun))")
                        + (longestBackgroundGap.map { g in
                            let m = Int(g / 60)
                            return L(", longest gap \(m)m", ", 최대 간격 \(m)분")
                        } ?? "")]
        for p in Provider.allCases {
            guard let c = providers[p] else { continue }
            let triggers = RefreshTrigger.allCases.compactMap { t in c.byTrigger[t].map { "\(t.rawValue) \($0)" } }
                .joined(separator: ", ")
            lines.append(L("\(p.displayName): iCloud reads \(c.attempts) / ok \(c.ok) (old value \(c.old)) / iCloud unavailable \(c.network)",
                           "\(p.displayName): iCloud 읽기 \(c.attempts) / 성공 \(c.ok) (오래된 값 \(c.old)) / iCloud 사용 불가 \(c.network)")
                         + L(" / Mac stopped \(c.stopped) / other \(c.otherErrors)", " / Mac 중단 \(c.stopped) / 기타 \(c.otherErrors)")
                         + (triggers.isEmpty ? "" : " [\(triggers)]")
                         + L(" / last ok \(d(c.lastOk))", " / 마지막 성공 \(d(c.lastOk))"))
        }
        return lines.joined(separator: "\n")
    }
}
