import PaceLeftKit
import SwiftUI

struct ProviderDetailView: View {
    let connectionKey: String

    @Environment(AppModel.self) private var model

    var body: some View {
        if let connection = model.connection(key: connectionKey) {
            content(connection)
        } else {
            ContentUnavailableView("Account turned off", systemImage: "person.crop.circle.badge.minus")
        }
    }

    private func content(_ connection: Connection) -> some View {
        let provider = connection.provider
        let state = model.state(connection) ?? ProviderState(provider: provider, accountId: "", status: .error,
                                                             connectionId: connection.id)
        let windows = state.snapshot?.windows ?? []
        let primary = windows.filter(\.isPrimary)
        let other = windows.filter { !$0.isPrimary && !$0.isDetail }
        let details = windows.filter(\.isDetail)

        return List {
            if let status = UsagePresentation.statusText(state, now: model.now) {
                Section {
                    Label(status, systemImage: state.status == .ok ? "clock" : "exclamationmark.triangle")
                        .foregroundStyle(state.statusTint)
                    if state.status == .ok, let hint = UsagePresentation.updateHint(state.snapshot, now: model.now) {
                        Label(hint, systemImage: "terminal").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if !primary.isEmpty {
                Section("Primary Limits") { ForEach(primary, id: \.id) { WindowDetailRow(window: $0, now: model.now, style: model.chartStyle) } }
            }
            if !other.isEmpty {
                Section("Other Limits") { ForEach(other, id: \.id) { WindowDetailRow(window: $0, now: model.now, style: model.chartStyle) } }
            }
            if !details.isEmpty {
                Section {
                    ForEach(details, id: \.id) { DetailShareRow(window: $0) }
                } header: {
                    Text("Breakdown")
                } footer: {
                    Text("Each item's share of the primary limit. These are not separate limits, so they don't add up.")
                }
            }
            Section("Info") {
                if let alias = connection.alias { LabeledContent("Account", value: alias) }
                LabeledContent("Plan", value: state.snapshot?.plan ?? UsagePresentation.missing)
                LabeledContent("Mac", value: connection.source.deviceName)
                LabeledContent("Last Success", value: dateText(state.lastSuccessAt))
                LabeledContent("Last Attempt", value: dateText(state.lastAttemptAt))
                if let su = state.snapshot?.sourceUpdatedAt {
                    LabeledContent("Provider Timestamp", value: dateText(su))
                }
            }
            Section {
                Text("Percentages are quota shares reported by the provider, not token counts. Values don't change after the reset time until the next refresh.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Color compares your pace with the baseline: green means within it, red means using faster than it. The tick shows how much would be left now if the limit were used evenly until the reset; it is not a forecast.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .brandList()
        .navigationTitle(connection.displayName)
        .refreshable { await model.refresh() }
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return UsagePresentation.missing }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// A share of a shared pool: shows how much of the pool this part used, never "remaining".
private struct DetailShareRow: View {
    let window: UsageWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.subheadline)
                Spacer()
                Text(UsagePresentation.usedText(window)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            RemainingBar(fraction: window.usedPercent.map { min(max($0 / 100, 0), 1) }, color: .secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.label) \(UsagePresentation.usedText(window))")
    }
}

private struct WindowDetailRow: View {
    let window: UsageWindow
    let now: Date
    var style: ChartStyle = .default

    var body: some View {
        if style == .ring {
            HStack(alignment: .center, spacing: 14) {
                GaugeRing(fraction: UsagePresentation.remainingFraction(window),
                          color: UsagePresentation.barSeverity(window, now: now).brandColor,
                          baseline: PaceCalculator.pace(window, now: now).map { $0.expectedRemainingPercent / 100 },
                          lineWidth: 6) {
                    Text(UsagePresentation.remainingText(window))
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .minimumScaleFactor(0.6)
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline)
                    if let reset = UsagePresentation.resetText(window.resetsAt, now: now) {
                        Text(reset).font(.caption).foregroundStyle(.secondary)
                    }
                    captions
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                MeterRow(window: window, title: title, now: now)
                captions
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private var captions: some View {
        if let baseline = UsagePresentation.baselineText(PaceCalculator.pace(window, now: now)) {
            Text(baseline).font(.caption2).foregroundStyle(.secondary)
        }
        if let reset = window.resetsAt {
            Text("Resets \(reset.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private var title: String { UsagePresentation.windowTitle(window) }
}
