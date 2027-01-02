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
        case widgetTimeline     // WidgetKit asked the widget for a new timeline
        case widgetRead         // that run's iCloud read ended (see widgetRead)
    }

    public var at: Date
    public var kind: Kind
    public var provider: Provider?
    public var trigger: RefreshTrigger?
    public var status: FetchStatus?
    public var errorCode: ErrorCode?
    /// iCloud was read, but the Mac's value was already old. nil in events from older versions.
    public var oldValue: Bool?
    /// Only in `widgetRead` events.
    public var widgetRead: WidgetReadOutcome?

    public init(at: Date, kind: Kind, provider: Provider? = nil, trigger: RefreshTrigger? = nil,
                status: FetchStatus? = nil, errorCode: ErrorCode? = nil, oldValue: Bool? = nil,
                widgetRead: WidgetReadOutcome? = nil) {
        self.at = at
        self.kind = kind
        self.provider = provider
        self.trigger = trigger
        self.status = status
        self.errorCode = errorCode
        self.oldValue = oldValue
        self.widgetRead = widgetRead
    }
}

/// Bounded JSON ring buffer of diagnostic events (App Group, so BG runs are recorded too).
/// Only the app uses it. The widget appends to `WidgetDiagnosticsLog`, whose events are read here too.
public actor DiagnosticsLog {
    public static let maxEvents = 3000
    public nonisolated let fileURL: URL
    private let widget: WidgetDiagnosticsLog
    private var cached: [DiagnosticEvent]?
    private var widgetPrunedOn: String?

    public init(fileURL: URL) {
        self.fileURL = fileURL
        widget = WidgetDiagnosticsLog(directory: fileURL.deletingLastPathComponent())
    }

    public static func inDirectory(_ directory: URL) -> DiagnosticsLog {
        DiagnosticsLog(fileURL: directory.appendingPathComponent("diagnostics-v1.json"))
    }

    public func append(_ event: DiagnosticEvent) {
        var events = load()
        events.append(event)
        if events.count > Self.maxEvents { events.removeFirst(events.count - Self.maxEvents) }
        save(events)
        let today = WidgetDiagnosticsLog.day(event.at)
        if widgetPrunedOn != today {
            widgetPrunedOn = today
            widget.prune(now: event.at)
        }
    }

    /// The app's events, then the widget's.
    public func events(since: Date? = nil) -> [DiagnosticEvent] {
        let all = load() + widget.events()
        guard let since else { return all }
        return all.filter { $0.at >= since }
    }

    public func clear() {
        cached = []
        try? FileManager.default.removeItem(at: fileURL)
        widget.clear()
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

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// The Macs that feed one account and when each last reported. For the Diagnostics screen; the log
/// itself never holds it.
public struct AccountContribution: Equatable, Sendable {
    public var provider: Provider
    /// Shown on screen only, never in the text report.
    public var name: String
    /// Newest first. Empty when no Mac has a record any more.
    public var macs: [MacReport]

    public init(provider: Provider, name: String, macs: [MacReport]) {
        self.provider = provider
        self.name = name
        self.macs = macs
    }

    /// One per connection, from the last successful iCloud read.
    public static func list(_ connections: [Connection], feeds: [MacFeed]) -> [AccountContribution] {
        connections.ordered().map { c in
            AccountContribution(provider: c.provider, name: c.displayName,
                                macs: feeds.first { $0.provider == c.provider && $0.source.isSameSource(as: c.source) }?.macs ?? [])
        }
    }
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
    /// Times iOS ran the widget's timeline. Not the refresh button: that is `RefreshTrigger.widget`.
    public var widgetTimelineRuns: Int
    public var lastWidgetTimelineRun: Date?
    /// Largest gap between widget timeline runs in the window (nil with fewer than two).
    public var longestWidgetTimelineGap: TimeInterval?
    /// How those runs' iCloud reads ended. Adds up to less than the runs if iOS ended some early.
    public var widgetReads: [WidgetReadOutcome: Int]
    /// Which Macs feed each account now, whatever the window. nil when iCloud wasn't read yet.
    public var accounts: [AccountContribution]?

    /// "Mac 1", "Mac 2": the same number for the same Mac in every account.
    public func macLabel(_ mac: MacReport) -> String {
        let ids = Set((accounts ?? []).flatMap { $0.macs.map(\.deviceId.uuidString) }).sorted()
        return "Mac \((ids.firstIndex(of: mac.deviceId.uuidString) ?? ids.count) + 1)"
    }

    public static func make(_ events: [DiagnosticEvent], now: Date, window: TimeInterval = 48 * 3600,
                            accounts: [AccountContribution]? = nil) -> DiagnosticsSummary {
        let since = now.addingTimeInterval(-window)
        let recent = events.filter { $0.at >= since && $0.at <= now }
        var providers: [Provider: ProviderCounts] = [:]
        var bgTimes: [Date] = []
        var expired = 0
        var widgetTimes: [Date] = []
        var widgetReads: [WidgetReadOutcome: Int] = [:]
        for e in recent {
            switch e.kind {
            case .backgroundTask: bgTimes.append(e.at); continue
            case .backgroundExpired: expired += 1; continue
            case .widgetTimeline: widgetTimes.append(e.at); continue
            case .widgetRead:
                if let outcome = e.widgetRead { widgetReads[outcome, default: 0] += 1 }
                continue
            case .fetch: break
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
            case .backgroundTask, .backgroundExpired, .widgetTimeline, .widgetRead: break
            }
            providers[p] = c
        }
        return DiagnosticsSummary(since: since, now: now, providers: providers, backgroundRuns: bgTimes.count,
                                  backgroundExpired: expired, lastBackgroundRun: bgTimes.max(),
                                  longestBackgroundGap: longestGap(bgTimes),
                                  widgetTimelineRuns: widgetTimes.count, lastWidgetTimelineRun: widgetTimes.max(),
                                  longestWidgetTimelineGap: longestGap(widgetTimes), widgetReads: widgetReads,
                                  accounts: accounts)
    }

    private static func longestGap(_ times: [Date]) -> TimeInterval? {
        let sorted = times.sorted()
        return zip(sorted.dropFirst(), sorted).map { $0.timeIntervalSince($1) }.max()
    }

    /// Plain-text report the user may copy. Contains counts and times only — no secrets, account
    /// ids or names, Mac names or usage values.
    public func report() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        func d(_ date: Date?) -> String { date.map { f.string(from: $0) } ?? "-" }
        func gap(_ gap: TimeInterval?) -> String {
            guard let gap else { return "" }
            let m = Int(gap / 60)
            return L(", longest gap \(m)m", ", 최대 간격 \(m)분")
        }
        func reads(_ outcome: WidgetReadOutcome) -> Int { widgetReads[outcome] ?? 0 }
        var lines = [L("PaceLeft diagnostics (\(d(since)) ~ \(d(now)))", "PaceLeft 진단 (\(d(since)) ~ \(d(now)))"),
                     L("Background runs \(backgroundRuns), expired \(backgroundExpired), last \(d(lastBackgroundRun))",
                       "백그라운드 실행 \(backgroundRuns)회, 시간 초과 \(backgroundExpired)회, 마지막 \(d(lastBackgroundRun))")
                        + gap(longestBackgroundGap),
                     L("Widget timeline runs \(widgetTimelineRuns), last \(d(lastWidgetTimelineRun))",
                       "위젯 타임라인 실행 \(widgetTimelineRuns)회, 마지막 \(d(lastWidgetTimelineRun))")
                        + gap(longestWidgetTimelineGap),
                     L("Widget iCloud reads: ok \(reads(.succeeded)) / timed out \(reads(.timedOut)) / failed \(reads(.failed)) / skipped \(reads(.skipped))",
                       "위젯 iCloud 읽기: 성공 \(reads(.succeeded)) / 시간 초과 \(reads(.timedOut)) / 실패 \(reads(.failed)) / 건너뜀 \(reads(.skipped))")]
        for p in Provider.allCases {
            guard let c = providers[p] else { continue }
            let triggers = RefreshTrigger.allCases.compactMap { t in c.byTrigger[t].map { "\(t == .widget ? L("widget refresh button", "위젯 새로고침 버튼") : t.rawValue) \($0)" } }
                .joined(separator: ", ")
            lines.append(L("\(p.displayName): iCloud reads \(c.attempts) / ok \(c.ok) (old value \(c.old)) / iCloud unavailable \(c.network)",
                           "\(p.displayName): iCloud 읽기 \(c.attempts) / 성공 \(c.ok) (오래된 값 \(c.old)) / iCloud 사용 불가 \(c.network)")
                         + L(" / Mac stopped \(c.stopped) / other \(c.otherErrors)", " / Mac 중단 \(c.stopped) / 기타 \(c.otherErrors)")
                         + (triggers.isEmpty ? "" : " [\(triggers)]")
                         + L(" / last ok \(d(c.lastOk))", " / 마지막 성공 \(d(c.lastOk))"))
        }
        if let accounts {
            var count: [Provider: Int] = [:]
            for a in accounts {
                count[a.provider, default: 0] += 1
                let macs = a.macs.map { L("\(macLabel($0)) last reported \(d($0.observedAt))", "\(macLabel($0)) 마지막 보고 \(d($0.observedAt))") }
                lines.append(L("\(a.provider.displayName) account \(count[a.provider]!): ", "\(a.provider.displayName) 계정 \(count[a.provider]!): ")
                             + (macs.isEmpty ? L("no Mac is sending", "보내는 Mac 없음") : macs.joined(separator: " / ")))
            }
        } else {
            lines.append(L("Macs per account: iCloud not read yet", "계정별 Mac: 아직 iCloud를 읽지 않음"))
        }
        return lines.joined(separator: "\n")
    }
}
