import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Even-pace baseline", .language(.ko))
struct PaceTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func w(_ kind: WindowKind, used: Double?, resetIn: TimeInterval, duration: Int?, detail: Bool = false) -> UsageWindow {
        UsageWindow(id: "x", label: "x", kind: kind, scope: "all", durationSeconds: duration, usedPercent: used,
                    remainingPercent: used.map { 100 - $0 }, resetsAt: now.addingTimeInterval(resetIn),
                    isPrimary: !detail, isDetail: detail)
    }

    @Test func fiveHourWindowHourlyBaseline() throws {
        // 2 of 5 hours elapsed → baseline 40 % used; actual 55 % → 15 pp over.
        let p = try #require(PaceCalculator.pace(w(.shortTerm, used: 55, resetIn: 3 * 3600, duration: 18_000), now: now))
        #expect(abs(p.expectedUsedPercent - 40) < 1e-9)
        #expect(abs(p.deltaPercent - 15) < 1e-9)
        #expect(p.status == .over && p.unit == .hour && p.allowancePerUnit == 20)
        #expect(abs(p.expectedRemainingPercent - 60) < 1e-9)
        #expect(UsagePresentation.paceText(p) == "기준선보다 15%p 더 씀")
        #expect(UsagePresentation.paceShortText(p) == "+15")
        #expect(UsagePresentation.baselineText(p) == "기준선 60% 남음 · 시간당 20%")
    }

    @Test func minuteResolution() throws {
        // 30 minutes into 5 hours → 10 %.
        let p = try #require(PaceCalculator.pace(w(.shortTerm, used: 10, resetIn: 4.5 * 3600, duration: 18_000), now: now))
        #expect(abs(p.expectedUsedPercent - 10) < 1e-9 && p.status == .onTrack)
        #expect(UsagePresentation.paceText(p) == "기준선과 비슷")
    }

    @Test func weeklyDailyBaseline() throws {
        // 3.5 of 7 days elapsed → 50 %; actual 30 % → 20 pp under.
        let p = try #require(PaceCalculator.pace(w(.weekly, used: 30, resetIn: 3.5 * 86_400, duration: 604_800), now: now))
        #expect(abs(p.expectedUsedPercent - 50) < 1e-9 && p.status == .under && p.unit == .day)
        #expect(UsagePresentation.baselineText(p) == "기준선 50% 남음 · 하루 14.3%")
        #expect(UsagePresentation.paceShortText(p) == "−20")
    }

    @Test func monthlyWithoutDurationUsesCalendarMonth() throws {
        // Reset 2027-01-04; start 2026-12-04 (31 days). Now = 2026-12-19T12:00Z → 15.5 / 31 = 50 %.
        let f = ISO8601DateFormatter()
        let reset = f.date(from: "2027-01-04T00:00:00Z")!
        let at = f.date(from: "2026-12-19T12:00:00Z")!
        let window = UsageWindow(id: "codex.monthly.total", label: "Monthly", kind: .monthly, scope: "total",
                                 durationSeconds: nil, usedPercent: 50, remainingPercent: 50, resetsAt: reset, isPrimary: true)
        let p = try #require(PaceCalculator.pace(window, now: at))
        #expect(p.windowStart == f.date(from: "2026-12-04T00:00:00Z"))
        #expect(abs(p.expectedUsedPercent - 50) < 1e-9 && p.status == .onTrack)
    }

    @Test func noBaselineWhenUnknown() {
        #expect(PaceCalculator.pace(w(.shortTerm, used: nil, resetIn: 3600, duration: 18_000), now: now) == nil)
        #expect(PaceCalculator.pace(w(.shortTerm, used: 10, resetIn: -1, duration: 18_000), now: now) == nil) // reset pending
        #expect(PaceCalculator.pace(w(.other, used: 10, resetIn: 3600, duration: nil), now: now) == nil)
        #expect(PaceCalculator.pace(w(.weekly, used: 10, resetIn: 3600, duration: 604_800, detail: true), now: now) == nil)
        #expect(PaceCalculator.pace(nil, now: now) == nil)
        #expect(UsagePresentation.paceText(nil) == nil)
    }

    @Test func barIsRedOnlyWhenOverBaseline() throws {
        // 2 of 5 hours elapsed: baseline 40% used.
        let over = w(.shortTerm, used: 55, resetIn: 3 * 3600, duration: 18_000)
        let near = w(.shortTerm, used: 43, resetIn: 3 * 3600, duration: 18_000)
        let under = w(.shortTerm, used: 10, resetIn: 3 * 3600, duration: 18_000)
        #expect(UsagePresentation.barSeverity(over, now: now) == .critical)
        #expect(UsagePresentation.barSeverity(near, now: now) == .normal)
        #expect(UsagePresentation.barSeverity(under, now: now) == .normal)
        // Nearly used up but at an even pace near the end of the cycle: still green.
        let late = w(.shortTerm, used: 92, resetIn: 0.25 * 3600, duration: 18_000)
        #expect(UsagePresentation.barSeverity(late, now: now) == .normal)
        // No baseline (no reset time): remaining-based colors as before.
        var noReset = over
        noReset.resetsAt = nil
        #expect(UsagePresentation.barSeverity(noReset, now: now) == UsagePresentation.severity(noReset))
        #expect(UsagePresentation.barSeverity(nil, now: now) == .unknown)
    }
}
