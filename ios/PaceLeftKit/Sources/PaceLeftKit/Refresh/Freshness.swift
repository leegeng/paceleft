import Foundation

public enum FreshnessLevel: String, Sendable, Equatable {
    /// ok status, within freshForSeconds, no relevant reset overdue.
    case fresh
    /// Has a last-good snapshot but it is old, overdue for reset, or the latest attempt failed.
    case stale
    /// Never succeeded.
    case unavailable
}

public struct WindowFreshness: Sendable, Equatable {
    public let windowId: String
    /// Reset time has passed but no new observation confirmed it: show "reset pending", keep the value.
    public let resetPending: Bool
}

public struct ProviderFreshness: Sendable, Equatable {
    public let level: FreshnessLevel
    public let age: TimeInterval?
    public let windows: [WindowFreshness]
    /// Snapshot time is in the future beyond tolerance: clocks disagree, treat as stale.
    public let clockSkew: Bool
}

/// Client-side freshness (app and widget re-evaluate with their own clock).
public enum FreshnessEvaluator {
    /// A value older than this is shown as stale.
    public static let freshForSeconds = 900

    /// Whether a value observed at `observedAt` is older than that.
    public static func isOld(_ observedAt: Date, now: Date, freshForSeconds: Int = freshForSeconds) -> Bool {
        now.timeIntervalSince(observedAt) > TimeInterval(freshForSeconds)
    }

    public static func evaluate(_ state: ProviderState, now: Date, skewTolerance: TimeInterval = 300) -> ProviderFreshness {
        guard let snapshot = state.snapshot else {
            return ProviderFreshness(level: .unavailable, age: nil, windows: [], clockSkew: false)
        }
        let age = now.timeIntervalSince(snapshot.fetchedAt)
        let skew = age < -skewTolerance
        let windows = snapshot.windows.map { w in
            WindowFreshness(windowId: w.id, resetPending: w.resetsAt.map { $0 <= now } ?? false)
        }
        let primaryOverdue = snapshot.windows.contains { w in
            w.isPrimary && (w.resetsAt.map { $0 <= now } ?? false)
        }
        let fresh = state.status == .ok && !skew && age <= TimeInterval(state.freshForSeconds) && !primaryOverdue
        return ProviderFreshness(level: fresh ? .fresh : .stale, age: max(0, age), windows: windows, clockSkew: skew)
    }
}
