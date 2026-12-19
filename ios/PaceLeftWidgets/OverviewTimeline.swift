import PaceLeftKit
import Foundation
import AppIntents
import WidgetKit

struct OverviewEntry: TimelineEntry {
    let date: Date
    let summaries: [WidgetProviderSummary]
    /// Most recent successful observation across providers, for the footer.
    let lastSuccessAt: Date?
    let state: State
    /// The app's chart preference (ring by default).
    var style: ChartStyle = .default

    enum State: Equatable {
        case ready
        case noProviders
        case needsUpdate     // cache written by a newer app version
        case sample          // placeholder / gallery only
    }
}

/// Reads the App Group cache, plus the Mac records in the user's iCloud when an account is turned
/// on. Never writes the cache or history.
struct OverviewProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> OverviewEntry { .sample(Date()) }

    func snapshot(for configuration: SelectAccountsIntent, in context: Context) async -> OverviewEntry {
        if context.isPreview { return .sample(Date()) }
        return Self.entries(now: Date(), selectedKeys: configuration.selectedKeys).first ?? .sample(Date())
    }

    func timeline(for configuration: SelectAccountsIntent, in context: Context) async -> Timeline<OverviewEntry> {
        let macValues = await Self.macPayloads()
        let now = Date()
        return Timeline(entries: Self.entries(now: now, selectedKeys: configuration.selectedKeys, macValues: macValues),
                        policy: .after(WidgetTimelinePlanner.reloadDate(now: now)))
    }

    static func entries(now: Date, selectedKeys: [String] = [], macValues: [CompanionPayload]? = nil) -> [OverviewEntry] {
        var envelope: SnapshotEnvelope?
        do {
            envelope = try cache()?.read()
        } catch SnapshotCacheError.unsupportedSchema {
            return [OverviewEntry(date: now, summaries: [], lastSuccessAt: nil, state: .needsUpdate)]
        } catch {
            envelope = nil
        }
        let connections = connectionStore()?.readIfPresent()
        if let current = envelope, let connections {
            envelope = CompanionOverlay.apply(macValues, to: current, connections: connections)
        }
        let style = ChartStyle.load(from: ChartStyle.sharedDefaults(
            appGroup: Bundle.main.object(forInfoDictionaryKey: "PaceLeftAppGroup") as? String))
        return WidgetTimelinePlanner.entryDates(envelope, now: now).map { date in
            let summaries = WidgetContent.summaries(envelope, connections: connections,
                                                    selectedKeys: selectedKeys, now: date)
            // Footer time covers only the accounts this widget shows.
            let last = summaries.compactMap(\.lastSuccessAt).max()
            return OverviewEntry(date: date, summaries: summaries, lastSuccessAt: last,
                                 state: summaries.isEmpty ? .noProviders : .ready, style: style)
        }
    }

    /// What the Macs last put in iCloud, when the app shows at least one account.
    /// Gives up after a few seconds (the widget has a short time budget). nil when not received or
    /// on any failure: then the cached values are shown as before.
    static func macPayloads(timeout: Duration = .seconds(5)) async -> [CompanionPayload]? {
        guard connectionStore()?.all().isEmpty == false,
              let store = CompanionCloudStore.fromBundle() else { return nil }
        return await withTaskGroup(of: [CompanionPayload]?.self) { tasks in
            tasks.addTask { try? await store.fetchAll() }
            tasks.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await tasks.next() ?? nil
            tasks.cancelAll()
            return first
        }
    }

    static func connectionStore() -> ConnectionStore? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PaceLeftAppGroup") as? String, !group.isEmpty else {
            return nil
        }
        return ConnectionStore.appGroup(group)
    }

    static func cache() -> SnapshotCache? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PaceLeftAppGroup") as? String, !group.isEmpty else {
            return nil
        }
        return SnapshotCache.appGroup(group)
    }
}

extension OverviewEntry {
    /// Example values for the widget gallery and placeholder only — never used in a real timeline.
    static func sample(_ now: Date) -> OverviewEntry {
        func w(_ id: String, _ kind: WindowKind, _ used: Double, _ reset: TimeInterval) -> UsageWindow {
            UsageWindow(id: id, label: kind == .shortTerm ? "5-hour" : "Weekly",
                        kind: kind, scope: "all", durationSeconds: kind == .shortTerm ? 18_000 : nil,
                        usedPercent: used, remainingPercent: 100 - used,
                        resetsAt: now.addingTimeInterval(reset), isPrimary: true)
        }
        func s(_ p: Provider, short: UsageWindow?, long: UsageWindow?) -> WidgetProviderSummary {
            // The id matches no connection, so sample rows never deep link anywhere real.
            WidgetProviderSummary(provider: p, connectionId: "sample", headline: long ?? short, short: short, long: long,
                                  freshness: .fresh, resetPending: false, status: nil, lastSuccessAt: now)
        }
        return OverviewEntry(date: now, summaries: [
            s(.claude, short: w("c.s", .shortTerm, 30, 7200), long: w("c.w", .weekly, 55, 259_200)),
            s(.codex, short: w("x.s", .shortTerm, 12, 10_800), long: w("x.w", .weekly, 40, 345_600)),
            s(.grok, short: nil, long: w("g.w", .weekly, 80, 86_400)),
        ], lastSuccessAt: now, state: .sample)
    }
}
