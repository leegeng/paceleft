import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Presentation rules", .language(.ko))
struct PresentationTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func w(_ used: Double?) -> UsageWindow {
        UsageWindow(id: "x", label: "5-hour", kind: .shortTerm, scope: "all", durationSeconds: 18_000,
                    usedPercent: used, remainingPercent: used.map { 100 - $0 }, resetsAt: nil, isPrimary: true)
    }

    @Test func windowTitleDoesNotRepeatThePeriod() {
        func win(_ label: String, _ kind: WindowKind, _ scope: String) -> UsageWindow {
            UsageWindow(id: "x", label: label, kind: kind, scope: scope, durationSeconds: nil,
                        usedPercent: 10, remainingPercent: 90, resetsAt: nil, isPrimary: false)
        }
        #expect(UsagePresentation.windowTitle(win("Weekly (opus)", .weekly, "opus")) == "주간 · opus")
        #expect(UsagePresentation.windowTitle(win("Monthly", .monthly, "total")) == "월간")
        #expect(UsagePresentation.windowTitle(win("Monthly (Code)", .monthly, "code")) == "월간 · Code")
        #expect(UsagePresentation.windowTitle(win("GrokBuild", .weekly, "grokbuild")) == "주간 · GrokBuild")
        #expect(UsagePresentation.windowTitle(win("Weekly", .weekly, "all")) == "주간")
        AppLanguage.$override.withValue(.en) {
            #expect(UsagePresentation.windowTitle(win("Weekly (opus)", .weekly, "opus")) == "Weekly · opus")
        }
    }

    @Test func percentAndSeverity() {
        #expect(UsagePresentation.remainingText(w(27.6)) == "72%")
        #expect(UsagePresentation.remainingText(w(nil)) == "—")
        #expect(UsagePresentation.remainingText(nil) == "—")
        #expect(UsagePresentation.severity(w(80)) == .warning)
        #expect(UsagePresentation.severity(w(95)) == .critical)
        #expect(UsagePresentation.severity(w(10)) == .normal)
        #expect(UsagePresentation.severity(w(nil)) == .unknown)
        #expect(UsagePresentation.remainingFraction(w(nil)) == nil)
        #expect(UsagePresentation.usedText(w(69.2)) == "70% 사용")
        #expect(UsagePresentation.usedText(w(nil)) == "—")
    }

    @Test func oldValuesSayHowToUpdate() {
        func hint(_ p: Provider, age: TimeInterval, resetIn: TimeInterval = 3600) -> String? {
            UsagePresentation.updateHint(makeSnapshot(p, fetchedAt: now.addingTimeInterval(-age),
                                                      reset: now.addingTimeInterval(resetIn)), now: now)
        }
        #expect(hint(.claude, age: 60) == nil)
        #expect(hint(.claude, age: 901) == "터미널에서 Claude Code를 쓰면 갱신됩니다.")
        #expect(hint(.claude, age: 60, resetIn: -1) != nil)
        for p in [Provider.codex, .grok] {
            #expect(hint(p, age: 901) == "Mac에서 새 값이 오지 않았습니다. Mac의 PaceLeft를 확인하세요.")
            #expect(hint(p, age: 60, resetIn: -1) == nil) // the next timed read brings it
        }
        #expect(UsagePresentation.updateHint(nil, now: now) == nil)
    }

    @Test func timeTexts() {
        #expect(UsagePresentation.resetText(now.addingTimeInterval(2 * 3600 + 13 * 60 + 5), now: now) == "2시간 13분 후 리셋")
        #expect(UsagePresentation.resetText(now.addingTimeInterval(-1), now: now) == "리셋 대기 중")
        #expect(UsagePresentation.resetText(nil, now: now) == nil)
        #expect(UsagePresentation.durationText(3 * 86_400 + 4 * 3600) == "3일 4시간")
        #expect(UsagePresentation.durationText(30) == "1분 미만")
        #expect(UsagePresentation.ageText(now.addingTimeInterval(-300), now: now) == "5분 전")
        #expect(UsagePresentation.ageText(nil, now: now) == "기록 없음")
    }
}
