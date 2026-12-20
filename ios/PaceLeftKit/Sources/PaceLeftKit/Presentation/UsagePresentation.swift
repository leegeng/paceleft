import Foundation

/// Display rules shared by the apps and the widget. Pure functions, testable.
/// Values are quota percentages, never token counts; missing values render as "—", never 0.
public enum UsagePresentation {
    public static let missing = "—"

    public enum Severity: String, Sendable, Equatable {
        case normal, warning, critical, unknown
    }

    /// Remaining percent text: "72%". Rounds down so "100%" means nothing was used.
    public static func remainingText(_ window: UsageWindow?) -> String {
        guard let r = window?.remainingPercent, r.isFinite else { return missing }
        return "\(Int(r.rounded(.down)))%"
    }

    /// Used share text for detail rows ("70% used"). Detail rows are shares of a shared pool, so
    /// "remaining" would be meaningless for them.
    public static func usedText(_ window: UsageWindow?) -> String {
        guard let u = window?.usedPercent, u.isFinite else { return missing }
        let n = Int(u.rounded(.up))
        return L("\(n)% used", "\(n)% 사용")
    }

    public static func severity(_ window: UsageWindow?) -> Severity {
        guard let r = window?.remainingPercent, r.isFinite else { return .unknown }
        if r <= 10 { return .critical }
        if r <= 25 { return .warning }
        return .normal
    }

    /// Progress (0…1) of *remaining* quota, nil when unknown.
    public static func remainingFraction(_ window: UsageWindow?) -> Double? {
        guard let r = window?.remainingPercent, r.isFinite else { return nil }
        return min(max(r / 100, 0), 1)
    }

    /// "Resets in 2h 13m", "Reset pending" when the time passed without a new observation.
    public static func resetText(_ resetsAt: Date?, now: Date) -> String? {
        guard let resetsAt else { return nil }
        let s = resetsAt.timeIntervalSince(now)
        if s <= 0 { return L("Reset pending", "리셋 대기 중") }
        let d = durationText(s)
        return L("Resets in \(d)", "\(d) 후 리셋")
    }

    /// Compact duration: "3d 4h" / "3일 4시간", "2h 13m" / "2시간 13분", "<1m" / "1분 미만".
    public static func durationText(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        if m < 1 { return L("<1m", "1분 미만") }
        let d = m / 1440, h = (m % 1440) / 60, mm = m % 60
        if d > 0 { return h > 0 ? L("\(d)d \(h)h", "\(d)일 \(h)시간") : L("\(d)d", "\(d)일") }
        if h > 0 { return mm > 0 ? L("\(h)h \(mm)m", "\(h)시간 \(mm)분") : L("\(h)h", "\(h)시간") }
        return L("\(mm)m", "\(mm)분")
    }

    /// "just now" / "방금", "5m ago" / "5분 전", "3h ago", "2d ago".
    public static func ageText(_ date: Date?, now: Date) -> String {
        guard let date else { return L("never", "기록 없음") }
        let s = now.timeIntervalSince(date)
        if s < 60 { return L("just now", "방금") }
        if s < 3600 { let n = Int(s / 60); return L("\(n)m ago", "\(n)분 전") }
        if s < 86_400 { let n = Int(s / 3600); return L("\(n)h ago", "\(n)시간 전") }
        let n = Int(s / 86_400)
        return L("\(n)d ago", "\(n)일 전")
    }

    /// Short label for a window kind used on cards.
    public static func kindLabel(_ window: UsageWindow) -> String {
        switch window.kind {
        case .shortTerm: window.durationSeconds == 18_000 ? L("5-hour", "5시간") : window.label
        case .weekly: L("Weekly", "주간")
        case .monthly: L("Monthly", "월간")
        case .other: window.label
        }
    }

    /// Detail-row title: the period, plus what the window covers when it is not the whole plan.
    /// Labels such as "Weekly (opus)" or "Monthly" already name the period, so only the
    /// part in parentheses (or nothing) is added: "Weekly · opus", not "Weekly · Weekly (opus)".
    public static func windowTitle(_ window: UsageWindow) -> String {
        let base = kindLabel(window)
        guard window.scope != "all", !window.scope.isEmpty else { return base }
        var detail = window.label.trimmingCharacters(in: .whitespaces)
        let periodWords = ["5-hour", "weekly", "monthly", "daily"]
        if let open = detail.firstIndex(of: "("), detail.hasSuffix(")"),
           periodWords.contains(detail[..<open].trimmingCharacters(in: .whitespaces).lowercased()) {
            detail = String(detail[detail.index(after: open)..<detail.index(before: detail.endIndex)])
                .trimmingCharacters(in: .whitespaces)
        } else if periodWords.contains(detail.lowercased()) {
            detail = ""
        }
        guard !detail.isEmpty, detail.caseInsensitiveCompare(base) != .orderedSame else { return base }
        return "\(base) · \(detail)"
    }

    /// How to get a newer value, for one that is old or past its reset. Claude's values arrive while
    /// Claude Code runs in a terminal. The Mac reads the others on a timer, so an old one means
    /// the Mac is off or its reads fail; the iPhone can't tell which.
    public static func updateHint(_ snapshot: UsageSnapshot?, now: Date) -> String? {
        guard let snapshot else { return nil }
        let old = FreshnessEvaluator.isOld(snapshot.fetchedAt, now: now)
        guard snapshot.provider == .claude else {
            return old ? L("No newer value from your Mac. Check PaceLeft there.",
                           "Mac에서 새 값이 오지 않았습니다. Mac의 PaceLeft를 확인하세요.") : nil
        }
        let resetPassed = snapshot.windows.contains { $0.isPrimary && ($0.resetsAt.map { $0 <= now } ?? false) }
        guard old || resetPassed else { return nil }
        return L("Use Claude Code in a terminal to update this.", "터미널에서 Claude Code를 쓰면 갱신됩니다.")
    }

    /// Status line for a card. nil when fresh and healthy.
    public static func statusText(_ state: ProviderState, now: Date) -> String? {
        switch state.status {
        case .error:
            return (state.error ?? SafeError(code: .network)).message
        case .ok:
            let f = FreshnessEvaluator.evaluate(state, now: now)
            if f.clockSkew { return L("Check the device clock", "기기 시각을 확인하세요") }
            return f.level == .stale ? L("Stale", "오래된 값") : nil
        }
    }
}
