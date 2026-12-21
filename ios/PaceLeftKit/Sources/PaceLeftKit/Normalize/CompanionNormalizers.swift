import Foundation

// Normalizers for the CLI interfaces the Mac app reads (docs/mac-app.md).
// They take only quota fields from the payload: everything else (account ids, model, cost,
// workspace, transcript paths) is ignored and never stored.

public enum CompanionNormalizer {
    /// Codex App Server `account/rateLimits/read` result (`GetAccountRateLimitsResponse`).
    public static func codexAppServer(_ data: Data) throws -> NormalizedUsage {
        try CodexAppServerNormalizer.normalize(try parse(data))
    }

    /// Claude Code Status Line stdin JSON. Throws `noSupportedWindows` when `rate_limits` is
    /// absent (non-subscription account, or before the session's first API response).
    public static func claudeStatusLine(_ data: Data) throws -> NormalizedUsage {
        try ClaudeStatusLineNormalizer.normalize(try parse(data))
    }

    /// `claude -p "/usage" --output-format stream-json` output: one JSON event per line, one of which
    /// carries `usage_report`. Gives the same two windows as the status line, with the same ids.
    public static func claudeUsage(_ data: Data) throws -> NormalizedUsage {
        let reports = data.split(separator: 0x0A).compactMap { (try? parse(Data($0)))?["usage_report"] }
        guard let report = reports.last(where: { $0.object != nil }) else {
            throw NormalizationError.noSupportedWindows(["usage_report: absent"])
        }
        return try ClaudeUsageNormalizer.normalize(report)
    }

    /// `grok usage --json` output (Grok Build CLI): the plan's shared weekly limit.
    public static func grokUsage(_ data: Data) throws -> NormalizedUsage {
        try GrokUsageNormalizer.normalize(try parse(data))
    }

    private static func parse(_ data: Data) throws -> JSONValue {
        do { return try JSONValue.parse(data) } catch { throw NormalizationError.malformed("body is not JSON") }
    }
}

// MARK: - Codex App Server

enum CodexAppServerNormalizer {
    static func normalize(_ result: JSONValue) throws -> NormalizedUsage {
        guard result.object != nil, let main = result["rateLimits"], main.object != nil else {
            throw NormalizationError.malformed("codex app-server: rateLimits missing")
        }
        var c = WindowCollector()

        func add(_ snapshot: JSONValue, scope: String, primary: Bool, path: String) {
            for slot in ["primary", "secondary"] {
                guard let w = snapshot[slot], w.object != nil else { continue }
                let seconds = w["windowDurationMins"]?.int.map { $0 * 60 }
                let (kind, label, slug) = WindowNaming.classify(seconds)
                let rawReset = w["resetsAt"]?.double
                c.addUsed(id: "codex.\(slug).\(scope)", label: label, kind: kind, scope: scope,
                          durationSeconds: seconds, usedPercent: w["usedPercent"]?.double,
                          resetsAt: TimestampParser.epochSeconds(rawReset), resetRaw: rawReset != nil,
                          isPrimary: primary && kind != .other, path: "\(path).\(slot)")
            }
        }

        add(main, scope: "all", primary: true, path: "rateLimits")
        let mainId = main["limitId"]?.string
        // Other metered buckets (e.g. a model-specific limit) stay separate and non-primary.
        for (id, snapshot) in (result["rateLimitsByLimitId"]?.object ?? [:]).sorted(by: { $0.key < $1.key })
        where id != mainId && id != "codex" && snapshot.object != nil {
            let scope = WindowNaming.slug(snapshot["limitName"]?.string ?? id)
            add(snapshot, scope: scope, primary: false, path: "rateLimitsByLimitId[\(scope)]")
        }
        return try c.finish(plan: plan(main["planType"]?.string))
    }

    static func plan(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw != "unknown" else { return nil }
        switch raw {
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        case "team": return "Team"
        case "business": return "Business"
        case "enterprise": return "Enterprise"
        case "edu": return "Edu"
        case "free": return "Free"
        case "go": return "Go"
        default: return raw
        }
    }
}

// MARK: - Grok Build CLI

enum GrokUsageNormalizer {
    /// Only plan, percent and reset time are taken; pay-as-you-go spending is ignored.
    static func normalize(_ result: JSONValue) throws -> NormalizedUsage {
        guard result.object != nil, let status = result["status"]?.string else {
            throw NormalizationError.malformed("grok usage: status missing")
        }
        guard status == "ok" else { throw NormalizationError.noSupportedWindows(["status: not ok"]) }
        // Other periods haven't been seen; they are refused rather than labelled as weekly.
        guard result["period"]?.string == "weekly" else {
            throw NormalizationError.noSupportedWindows(["period: not weekly"])
        }
        var c = WindowCollector()
        if let partial = result["partialFailure"], partial != .null { c.note("partialFailure: present") }
        let reset = result["resetsAt"]
        c.addUsed(id: "grok.weekly.all", label: "Weekly", kind: .weekly, scope: "all",
                  durationSeconds: WindowNaming.week, usedPercent: result["usedPercent"]?.double,
                  resetsAt: TimestampParser.iso8601(reset?.string), resetRaw: reset != nil && reset != .null,
                  isPrimary: true, path: "usedPercent")
        return try c.finish(plan: result["plan"]?.string)
    }
}

// MARK: - Claude Code `/usage`

enum ClaudeUsageNormalizer {
    /// Model-specific weekly limits are left out: the status line doesn't report them, so they would
    /// come and go depending on which source was read last.
    static func normalize(_ report: JSONValue) throws -> NormalizedUsage {
        guard let limits = report["rate_limits"]?["limits"]?.array else {
            throw NormalizationError.noSupportedWindows(["rate_limits.limits: absent"])
        }
        var c = WindowCollector()
        let windows: [(kind: String, id: String, label: String, window: WindowKind, seconds: Int)] = [
            ("session", "claude.short.all", "5-hour", .shortTerm, WindowNaming.fiveHours),
            ("weekly_all", "claude.weekly.all", "Weekly", .weekly, WindowNaming.week),
        ]
        for w in windows {
            guard let value = limits.first(where: { $0["kind"]?.string == w.kind }) else {
                c.note("limits.\(w.kind): absent")
                continue
            }
            let reset = value["resets_at"]
            c.addUsed(id: w.id, label: w.label, kind: w.window, scope: "all", durationSeconds: w.seconds,
                      usedPercent: value["percent"]?.double, resetsAt: TimestampParser.iso8601(reset?.string),
                      resetRaw: reset != nil && reset != .null, isPrimary: true, path: "limits.\(w.kind)")
        }
        return try c.finish(plan: nil)
    }
}

// MARK: - Claude Code Status Line

enum ClaudeStatusLineNormalizer {
    static func normalize(_ input: JSONValue) throws -> NormalizedUsage {
        guard input.object != nil else { throw NormalizationError.malformed("claude status line: root is not an object") }
        guard let limits = input["rate_limits"], limits.object != nil else {
            throw NormalizationError.noSupportedWindows(["rate_limits: absent"])
        }
        var c = WindowCollector()
        let windows: [(key: String, id: String, label: String, kind: WindowKind, seconds: Int)] = [
            ("five_hour", "claude.short.all", "5-hour", .shortTerm, WindowNaming.fiveHours),
            ("seven_day", "claude.weekly.all", "Weekly", .weekly, WindowNaming.week),
        ]
        for w in windows {
            guard let value = limits[w.key], value.object != nil else {
                c.note("rate_limits.\(w.key): absent")
                continue
            }
            let reset = value["resets_at"]
            let resetsAt = TimestampParser.epochSeconds(reset?.double) ?? TimestampParser.iso8601(reset?.string)
            c.addUsed(id: w.id, label: w.label, kind: w.kind, scope: "all", durationSeconds: w.seconds,
                      usedPercent: value["used_percentage"]?.double, resetsAt: resetsAt,
                      resetRaw: reset != nil && reset != .null, isPrimary: true, path: "rate_limits.\(w.key)")
        }
        return try c.finish(plan: nil)
    }
}
