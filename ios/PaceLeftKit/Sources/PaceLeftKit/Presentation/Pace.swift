import Foundation

/// Usage compared with an even-spending baseline over the current window.
///
/// Baseline: if the quota were spent evenly from the window start to the reset, by now
/// `elapsed / duration × 100` percent would be used. `delta` is how far actual use is above (+) or
/// below (−) that line, in percentage points. Resolution is continuous (minute-level for 5-hour
/// windows); `allowance` restates the same line per hour (≤ 1 day windows) or per day.
///
/// This is not a forecast and says nothing about future behavior; it is only "where an even pace
/// would be now".
public struct UsagePace: Sendable, Equatable {
    public enum Unit: String, Sendable { case hour, day }
    public enum Status: String, Sendable { case over, onTrack, under }

    public let windowStart: Date
    public let windowEnd: Date
    /// 0…1 of the window that has elapsed.
    public let elapsedFraction: Double
    /// Even-pace usage expected by now, 0…100.
    public let expectedUsedPercent: Double
    /// Actual used − expected, in percentage points.
    public let deltaPercent: Double
    public let unit: Unit
    /// Even-pace share per unit (e.g. 20 %/hour for 5 hours, 14.3 %/day for a week).
    public let allowancePerUnit: Double
    public let status: Status

    /// Remaining percent the baseline would leave now (for a marker on a "remaining" bar).
    public var expectedRemainingPercent: Double { 100 - expectedUsedPercent }
}

public enum PaceCalculator {
    /// |delta| below this counts as on track.
    public static let tolerance: Double = 5

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// nil when the window has no reset, no usage value, an unknown length, or the reset already
    /// passed (values are stale until the next observation).
    public static func pace(_ window: UsageWindow?, now: Date) -> UsagePace? {
        guard let window, !window.isDetail, let used = window.usedPercent, used.isFinite,
              let end = window.resetsAt, end > now, let start = windowStart(window, end: end) else { return nil }
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return nil }
        let elapsed = min(max(now.timeIntervalSince(start) / duration, 0), 1)
        let expected = elapsed * 100
        let delta = used - expected
        let unit: UsagePace.Unit = duration <= 86_400 ? .hour : .day
        let unitSeconds: Double = unit == .hour ? 3600 : 86_400
        let status: UsagePace.Status = delta >= tolerance ? .over : (delta <= -tolerance ? .under : .onTrack)
        return UsagePace(windowStart: start, windowEnd: end, elapsedFraction: elapsed,
                         expectedUsedPercent: expected, deltaPercent: delta, unit: unit,
                         allowancePerUnit: 100 * unitSeconds / duration, status: status)
    }

    static func windowStart(_ w: UsageWindow, end: Date) -> Date? {
        if let d = w.durationSeconds, d > 0 { return end.addingTimeInterval(-Double(d)) }
        switch w.kind {
        case .weekly: return end.addingTimeInterval(-604_800)
        case .monthly: return utc.date(byAdding: .month, value: -1, to: end)
        case .shortTerm, .other: return nil
        }
    }
}

extension UsagePresentation {
    /// "12 pts over baseline" / "기준선보다 12%p 더 씀", "under", "On baseline" / "기준선과 비슷".
    public static func paceText(_ pace: UsagePace?) -> String? {
        guard let pace else { return nil }
        let d = Int(abs(pace.deltaPercent).rounded())
        switch pace.status {
        case .over: return L("\(d) pts over baseline", "기준선보다 \(d)%p 더 씀")
        case .under: return L("\(d) pts under baseline", "기준선보다 \(d)%p 덜 씀")
        case .onTrack: return L("On baseline", "기준선과 비슷")
        }
    }

    /// Compact form for widgets: "+12", "−8", "±0".
    public static func paceShortText(_ pace: UsagePace?) -> String? {
        guard let pace else { return nil }
        let d = Int(pace.deltaPercent.rounded())
        if d > 0 { return "+\(d)" }
        if d < 0 { return "−\(abs(d))" }
        return "±0"
    }

    /// Expressed as *remaining*, like every other figure on screen, so it compares directly with
    /// "58% left": "Baseline 57% left · 20% per hour" / "기준선 57% 남음 · 시간당 20%".
    public static func baselineText(_ pace: UsagePace?) -> String? {
        guard let pace else { return nil }
        let expected = Int(pace.expectedRemainingPercent.rounded())
        let per = pace.allowancePerUnit
        let perText = abs(per - per.rounded()) < 0.05 ? "\(Int(per.rounded()))%" : String(format: "%.1f%%", per)
        if pace.unit == .hour {
            return L("Baseline \(expected)% left · \(perText) per hour", "기준선 \(expected)% 남음 · 시간당 \(perText)")
        }
        return L("Baseline \(expected)% left · \(perText) per day", "기준선 \(expected)% 남음 · 하루 \(perText)")
    }

    /// Bar color: compared with the even-pace baseline when there is one — red (.critical) when
    /// using faster than the baseline, green (.normal) when within or below it. Windows without a
    /// baseline keep the remaining-based severity.
    public static func barSeverity(_ window: UsageWindow?, now: Date) -> Severity {
        guard window?.remainingPercent != nil else { return .unknown }
        guard let pace = PaceCalculator.pace(window, now: now) else { return severity(window) }
        return pace.status == .over ? .critical : .normal
    }
}
