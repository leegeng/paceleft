import Foundation
import PaceLeftKit

/// Made-up values for the sample view, and for `-PaceLeftMock` in Debug builds. Stands in for iCloud,
/// so the screens work without a Mac. Always labelled as sample data.
struct SampleSource: CompanionSource {
    static let mac = MacSource(deviceId: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, deviceName: "Mac mini")
    /// Signed in to two of the same accounts, but reported them earlier.
    static let laptop = MacSource(deviceId: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, deviceName: "MacBook Air")

    static let connections: [Connection] = [
        connection(.claude, "a1", "jo***@home.example", String(localized: "Personal"), 0),
        connection(.claude, "a2", "jo***@work.example", String(localized: "Work"), 1),
        connection(.codex, "b1", "jo***@home.example", nil, 2),
        connection(.grok, "c1", "jo***@home.example", nil, 3),
    ]

    private static func connection(_ provider: Provider, _ account: String, _ label: String, _ alias: String?, _ order: Double) -> Connection {
        var source = mac
        source.account = MacAccount(id: account, label: label)
        var c = Connection(provider: provider, source: source, createdAt: Date(timeIntervalSince1970: order))
        c.alias = alias
        return c
    }

    func fetchAll() async throws(CompanionSyncError) -> [CompanionPayload] {
        let now = Date(), hour = 3600.0, day = 86_400.0
        func window(_ p: Provider, _ kind: WindowKind, _ used: Double, _ reset: TimeInterval) -> UsageWindow {
            let short = kind == .shortTerm
            return UsageWindow(id: "\(p.rawValue).\(short ? "short" : "weekly").all", label: short ? "5-hour" : "Weekly", kind: kind,
                               scope: "all", durationSeconds: short ? 18_000 : 604_800, usedPercent: used,
                               remainingPercent: 100 - used, resetsAt: now.addingTimeInterval(reset), isPrimary: true)
        }
        // One value is old, to show what that looks like.
        let values: [(plan: String?, age: TimeInterval, windows: [UsageWindow])] = [
            (nil, 0, [window(.claude, .shortTerm, 42, 2.25 * hour), window(.claude, .weekly, 81.5, 3 * day)]),
            (nil, 2 * hour, [window(.claude, .shortTerm, 9, 4.5 * hour), window(.claude, .weekly, 37, 4.2 * day)]),
            ("Plus", 0, [window(.codex, .shortTerm, 18, 4 * hour), window(.codex, .weekly, 55, 5 * day)]),
            ("SuperGrok", 0, [window(.grok, .weekly, 93, day + 2 * hour)]),
        ]
        func payload(_ c: Connection, _ v: (plan: String?, age: TimeInterval, windows: [UsageWindow]), from mac: MacSource, age: TimeInterval) -> CompanionPayload {
            var source = mac
            source.account = c.source.account
            return CompanionPayload(source: source, provider: c.provider, observationId: UUID(), plan: v.plan,
                                    observedAt: now.addingTimeInterval(-age), windows: v.windows)
        }
        let all = Array(zip(Self.connections, values))
        return all.map { payload($0, $1, from: Self.mac, age: $1.age) }
            + [payload(all[0].0, all[0].1, from: Self.laptop, age: 20 * 60), payload(all[2].0, all[2].1, from: Self.laptop, age: 3 * hour)]
    }
}
