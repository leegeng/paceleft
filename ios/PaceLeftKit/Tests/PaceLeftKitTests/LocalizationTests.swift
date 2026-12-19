import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Localization")
struct LocalizationTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func unsupportedLanguagesFallBackToEnglish() {
        #expect(AppLanguage.resolve("ko") == .ko)
        #expect(AppLanguage.resolve("ko-KR") == .ko)
        #expect(AppLanguage.resolve("en") == .en)
        #expect(AppLanguage.resolve("ja") == .en)
        #expect(AppLanguage.resolve("zh-Hans") == .en)
        #expect(AppLanguage.resolve(nil) == .en)
    }

    @Test(.language(.en)) func englishTexts() {
        #expect(UsagePresentation.resetText(now.addingTimeInterval(2 * 3600 + 13 * 60), now: now) == "Resets in 2h 13m")
        #expect(UsagePresentation.resetText(now.addingTimeInterval(-1), now: now) == "Reset pending")
        #expect(UsagePresentation.durationText(3 * 86_400 + 4 * 3600) == "3d 4h")
        #expect(UsagePresentation.durationText(30) == "<1m")
        #expect(UsagePresentation.ageText(now.addingTimeInterval(-300), now: now) == "5m ago")
        #expect(UsagePresentation.ageText(nil, now: now) == "never")
        let pace = UsagePace(windowStart: now, windowEnd: now, elapsedFraction: 0.43, expectedUsedPercent: 43,
                             deltaPercent: 12, unit: .hour, allowancePerUnit: 20, status: .over)
        #expect(UsagePresentation.paceText(pace) == "12 pts over baseline")
        #expect(UsagePresentation.baselineText(pace) == "Baseline 57% left · 20% per hour")
    }

    @Test(.language(.ko)) func koreanTexts() {
        #expect(UsagePresentation.resetText(now.addingTimeInterval(2 * 3600 + 13 * 60), now: now) == "2시간 13분 후 리셋")
        #expect(UsagePresentation.ageText(now.addingTimeInterval(-300), now: now) == "5분 전")
    }

    /// Only a code is stored, so a cached error follows the current language.
    @Test func cachedErrorMessagesFollowCurrentLanguage() throws {
        let saved = try JSONCoding.decoder().decode(SafeError.self, from: JSONCoding.encoder().encode(SafeError(code: .network)))
        AppLanguage.$override.withValue(.ko) { #expect(saved.message.hasPrefix("지금은 iCloud")) }
        AppLanguage.$override.withValue(.en) { #expect(saved.message.hasPrefix("iCloud isn't available")) }
    }
}
