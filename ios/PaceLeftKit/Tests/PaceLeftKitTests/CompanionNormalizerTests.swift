import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Companion normalizers (official interfaces)")
struct CompanionNormalizerTests {
    private func window(_ u: NormalizedUsage, _ id: String) -> UsageWindow? { u.windows.first { $0.id == id } }

    // MARK: Codex App Server

    @Test func codexAppServerLiveShape() throws {
        let u = try CompanionNormalizer.codexAppServer(Fixtures.data("codex", "app-server-rate-limits"))
        #expect(u.plan == "Plus")
        let short = try #require(window(u, "codex.short.all"))
        #expect(short.kind == .shortTerm && short.isPrimary && short.durationSeconds == 18_000)
        #expect(short.usedPercent == 28 && short.remainingPercent == 72)
        #expect(short.resetsAt == Date(timeIntervalSince1970: 1_797_094_800))
        let weekly = try #require(window(u, "codex.weekly.all"))
        #expect(weekly.isPrimary && weekly.usedPercent == 66)
        #expect(u.windows.count == 2)
    }

    @Test func codexAppServerExtraBucketsStaySeparate() throws {
        let body = Data.json("""
        {"rateLimits":{"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1797094800}},
         "rateLimitsByLimitId":{
           "codex":{"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":300}},
           "codex_spark":{"limitId":"codex_spark","limitName":"GPT Spark","primary":{"usedPercent":4,"windowDurationMins":10080}}}}
        """)
        let u = try CompanionNormalizer.codexAppServer(body)
        #expect(window(u, "codex.short.all")?.isPrimary == true)
        let spark = try #require(window(u, "codex.weekly.gpt_spark"))
        #expect(!spark.isPrimary && spark.usedPercent == 4)
        // The main bucket is not duplicated from rateLimitsByLimitId.
        #expect(u.windows.count == 2)
    }

    @Test func codexAppServerWithoutWindowsIsUnsupported() throws {
        let body = Data.json(#"{"rateLimits":{"limitId":"codex","primary":null,"secondary":null}}"#)
        #expect(throws: NormalizationError.self) { try CompanionNormalizer.codexAppServer(body) }
        #expect(throws: NormalizationError.malformed("codex app-server: rateLimits missing")) {
            try CompanionNormalizer.codexAppServer(Data.json("{}"))
        }
    }

    @Test func codexAppServerRejectsOutOfRangeWithoutClamping() throws {
        let body = Data.json("""
        {"rateLimits":{"primary":{"usedPercent":140,"windowDurationMins":300},
                       "secondary":{"usedPercent":50,"windowDurationMins":10080}}}
        """)
        let u = try CompanionNormalizer.codexAppServer(body)
        #expect(window(u, "codex.short.all") == nil)
        #expect(window(u, "codex.weekly.all")?.usedPercent == 50)
        #expect(u.diagnostics.contains { $0.contains("out of range") })
    }

    // MARK: Claude Status Line

    @Test func claudeStatusLineDocumentedShape() throws {
        let u = try CompanionNormalizer.claudeStatusLine(Fixtures.data("claude", "statusline"))
        let short = try #require(window(u, "claude.short.all"))
        #expect(short.isPrimary && short.usedPercent == 23.5 && short.remainingPercent == 76.5)
        #expect(short.resetsAt == Date(timeIntervalSince1970: 1_797_094_800))
        let weekly = try #require(window(u, "claude.weekly.all"))
        #expect(weekly.isPrimary && weekly.usedPercent == 41)
        #expect(u.plan == nil)
        // Nothing but quota windows comes out of the payload.
        #expect(u.windows.count == 2)
        #expect(!u.diagnostics.joined().contains("synthetic"))
    }

    @Test func claudeStatusLineBeforeFirstResponseHasNoWindows() throws {
        let noLimits = Data.json(#"{"model":{"id":"x"},"session_id":"s"}"#)
        #expect(throws: NormalizationError.noSupportedWindows(["rate_limits: absent"])) {
            try CompanionNormalizer.claudeStatusLine(noLimits)
        }
        let nullLimits = Data.json(#"{"rate_limits":null}"#)
        #expect(throws: NormalizationError.self) { try CompanionNormalizer.claudeStatusLine(nullLimits) }
    }

    @Test func claudeStatusLinePartialAndNullPercent() throws {
        let body = Data.json(#"{"rate_limits":{"five_hour":{"used_percentage":null,"resets_at":null},"seven_day":{"used_percentage":12}}}"#)
        let u = try CompanionNormalizer.claudeStatusLine(body)
        #expect(window(u, "claude.short.all") == nil)
        let weekly = try #require(window(u, "claude.weekly.all"))
        #expect(weekly.usedPercent == 12 && weekly.resetsAt == nil)
        #expect(!u.diagnostics.contains { $0.contains("unparseable reset") })
    }

    @Test func claudeStatusLineAcceptsISOReset() throws {
        let body = Data.json(#"{"rate_limits":{"five_hour":{"used_percentage":5,"resets_at":"2026-12-13T06:10:00Z"}}}"#)
        let u = try CompanionNormalizer.claudeStatusLine(body)
        #expect(window(u, "claude.short.all")?.resetsAt == Fixtures.iso("2026-12-13T06:10:00Z"))
    }

    @Test func claudeUsageGivesTheStatusLineWindows() throws {
        let events = Data.json(#"{"type":"system","subtype":"init","session_id":"synthetic"}"# + "\n")
            + Data.json(#"{"type":"assistant","usage_report":{"rate_limits":{"limits":["#)
            + Data.json(#"{"kind":"session","percent":3,"resets_at":"2026-12-21T08:30:00+00:00"},"#)
            + Data.json(#"{"kind":"weekly_all","percent":12,"resets_at":null},"#)
            + Data.json(#"{"kind":"weekly_scoped","percent":50,"resets_at":null,"scope":{"model":{"display_name":"X"}}}]}}}"#)
            + Data.json("\nnot json\n")
        let u = try CompanionNormalizer.claudeUsage(events)
        #expect(u.windows.count == 2 && u.plan == nil)
        let short = try #require(window(u, "claude.short.all"))
        #expect(short.isPrimary && short.usedPercent == 3 && short.resetsAt == Fixtures.iso("2026-12-21T08:30:00Z"))
        let weekly = try #require(window(u, "claude.weekly.all"))
        #expect(weekly.isPrimary && weekly.usedPercent == 12 && weekly.resetsAt == nil)
    }

    @Test(arguments: ["", "not json", #"{"type":"result","result":"ok"}"#, #"{"usage_report":null}"#,
                      #"{"usage_report":{"rate_limits":null}}"#, #"{"usage_report":{"rate_limits":{"limits":[]}}}"#])
    func claudeUsageWithoutLimitsIsRefused(_ text: String) {
        #expect(throws: NormalizationError.self) { try CompanionNormalizer.claudeUsage(.json(text)) }
    }
}
