import Foundation

/// Output of a provider normalizer before it becomes a `UsageSnapshot`.
public struct NormalizedUsage: Sendable, Equatable {
    public var plan: String?
    public var windows: [UsageWindow]
    public var sourceUpdatedAt: Date?
    /// Safe diagnostics (field paths and reasons only, never values that could identify the user).
    public var diagnostics: [String]
    /// Account the source reported, when it did. In memory only; see `AccountIdentity`.
    public var identity: AccountIdentity?

    public init(plan: String?, windows: [UsageWindow], sourceUpdatedAt: Date? = nil, diagnostics: [String] = []) {
        self.plan = plan
        self.windows = windows
        self.sourceUpdatedAt = sourceUpdatedAt
        self.diagnostics = diagnostics
    }
}

public enum NormalizationError: Error, Equatable, Sendable {
    /// Body is not the expected structure.
    case malformed(String)
    /// Structurally fine, but the account exposes no supported measurement.
    case noSupportedWindows([String])
}

/// Collects windows and enforces contract rules shared by every provider.
struct WindowCollector {
    private(set) var windows: [UsageWindow] = []
    private(set) var diagnostics: [String] = []

    mutating func note(_ message: String) { diagnostics.append(message) }

    /// Adds a window from a source-reported USED percent (0…100).
    /// Invalid values drop only this measurement; they are never clamped.
    mutating func addUsed(
        id: String, label: String, kind: WindowKind, scope: String,
        durationSeconds: Int?, usedPercent: Double?, resetsAt: Date?,
        resetRaw: Bool = false, isPrimary: Bool, isDetail: Bool = false, path: String
    ) {
        guard let used = usedPercent else {
            note("\(path): missing percent")
            return
        }
        guard used.isFinite, (0...100).contains(used) else {
            note("\(path): percent out of range")
            return
        }
        if resetRaw && resetsAt == nil { note("\(path): unparseable reset") }
        guard !windows.contains(where: { $0.id == id }) else {
            note("\(path): duplicate window id \(id)")
            return
        }
        var primary = isPrimary && !isDetail
        if primary, windows.contains(where: { $0.kind == kind && $0.isPrimary }) { primary = false }
        windows.append(UsageWindow(
            id: id, label: label, kind: kind, scope: scope, durationSeconds: durationSeconds,
            usedPercent: used, remainingPercent: 100 - used, resetsAt: resetsAt,
            isPrimary: primary, isDetail: isDetail
        ))
    }

    func finish(plan: String?, sourceUpdatedAt: Date? = nil) throws -> NormalizedUsage {
        guard windows.contains(where: { !$0.isDetail }) else {
            throw NormalizationError.noSupportedWindows(diagnostics)
        }
        return NormalizedUsage(plan: plan, windows: windows, sourceUpdatedAt: sourceUpdatedAt, diagnostics: diagnostics)
    }
}

enum WindowNaming {
    static let fiveHours = 18_000
    static let week = 604_800

    /// Kind and label from a duration in seconds. Unknown durations are `other`, never guessed.
    static func classify(_ seconds: Int?) -> (kind: WindowKind, label: String, slug: String) {
        switch seconds {
        case fiveHours?: return (.shortTerm, "5-hour", "short")
        case week?: return (.weekly, "Weekly", "weekly")
        case let s? where s > 0 && s % 3600 == 0 && s < 86_400:
            return (.other, "\(s / 3600)-hour", "h\(s / 3600)")
        case let s? where s > 0 && s % 86_400 == 0:
            return (.other, "\(s / 86_400)-day", "d\(s / 86_400)")
        case let s? where s > 0: return (.other, "\(s / 60)-minute", "m\(s / 60)")
        default: return (.other, "Limit", "unknown")
        }
    }

    static func slug(_ raw: String) -> String {
        let lowered = raw.lowercased()
        let mapped = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "_" }
        let collapsed = String(mapped).split(separator: "_").joined(separator: "_")
        return collapsed.isEmpty ? "unknown" : collapsed
    }
}
