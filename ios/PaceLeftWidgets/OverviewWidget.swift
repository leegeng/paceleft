import PaceLeftKit
import SwiftUI
import WidgetKit

struct OverviewWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetContent.overviewKind, intent: SelectAccountsIntent.self,
                               provider: OverviewProvider()) { entry in
            OverviewWidgetView(entry: entry)
                .containerBackground(Brand.background, for: .widget)
        }
        .configurationDisplayName("AI Usage")
        .description("Shows remaining usage and reset times for your accounts. Choose accounts in Edit Widget.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct OverviewWidgetView: View {
    let entry: OverviewEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch entry.state {
        case .noProviders:
            MessageView(text: String(localized: "Choose an account in the app"))
                .widgetURL(DeepLink.dashboard.url)
        case .needsUpdate:
            MessageView(text: String(localized: "Update the app"))
                .widgetURL(DeepLink.dashboard.url)
        case .ready, .sample:
            switch (family, entry.style) {
            case (.systemMedium, .ring): MediumRingView(entry: entry)
            case (.systemMedium, .bar): MediumView(entry: entry)
            case (_, .ring): SmallRingView(entry: entry)
            default: SmallView(entry: entry)
            }
        }
    }
}

// MARK: Small — up to 4 rows: name, headline remaining, bar.

private struct SmallView: View {
    let entry: OverviewEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(entry.summaries, id: \.key) { s in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 3) {
                        ProviderDot(provider: s.provider, size: 6)
                        Text(s.provider.displayName).font(.caption2.weight(.semibold)).lineLimit(1)
                            .layoutPriority(1)
                        if let alias = s.alias {
                            Text(alias).font(.caption2).foregroundStyle(Brand.secondaryText).lineLimit(1)
                        }
                        StatusMark(summary: s)
                        Spacer(minLength: 2)
                        Text(UsagePresentation.remainingText(s.headline))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .contentTransition(.numericText())
                            .invalidatableContent()
                    }
                    WidgetBar(window: s.headline, now: entry.date)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(rowLabel(s, now: entry.date))
            }
            Spacer(minLength: 0)
            Footer(entry: entry)
        }
        .widgetURL(DeepLink.dashboard.url)
    }
}

// MARK: Medium — one column per provider: short and long remaining, reset, status.

private struct MediumView: View {
    let entry: OverviewEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(entry.summaries, id: \.key) { s in
                    Link(destination: DeepLink.connection(s.provider, s.connectionId).url) {
                        ProviderColumn(summary: s, now: entry.date)
                    }
                }
            }
            Spacer(minLength: 0)
            Footer(entry: entry)
        }
    }
}

private struct ProviderColumn: View {
    let summary: WidgetProviderSummary
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                ProviderDot(provider: summary.provider, size: 6)
                Text(summary.provider.displayName).font(.caption.weight(.semibold)).lineLimit(1)
                StatusMark(summary: summary)
            }
            if let alias = summary.alias {
                Text(alias).font(.system(size: 10)).foregroundStyle(Brand.secondaryText).lineLimit(1)
            }
            ForEach(summary.shownWindows, id: \.id) { slot in
                MetricLine(window: slot.window, fallbackLabel: slot.fallback, now: now)
            }
            if summary.resetPending {
                Text("Reset pending").font(.system(size: 10)).foregroundStyle(.secondary)
            } else if let r = summary.headline?.resetsAt {
                Text(r, style: .relative).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let status = summary.status {
                Text(status).font(.system(size: 10, weight: .semibold)).foregroundStyle(Brand.amber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowLabel(summary, now: now))
    }
}

private struct MetricLine: View {
    let window: UsageWindow?
    let fallbackLabel: String
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                Text(window.map(UsagePresentation.kindLabel) ?? fallbackLabel)
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Text(UsagePresentation.remainingText(window)).font(.caption2.monospacedDigit().weight(.semibold))
                    .contentTransition(.numericText())
                    .invalidatableContent()
            }
            WidgetBar(window: window, now: now)
        }
    }
}

private struct WidgetBar: View {
    let window: UsageWindow?
    let now: Date

    var body: some View {
        let severity = UsagePresentation.barSeverity(window, now: now)
        let baseline = PaceCalculator.pace(window, now: now).map { $0.expectedRemainingPercent / 100 }
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.track).frame(height: 4)
                if let f = UsagePresentation.remainingFraction(window) {
                    Capsule().fill(severity.brandColor).frame(width: max(geo.size.width * f, f > 0 ? 3 : 0), height: 4)
                        .widgetAccentable()
                }
                if let baseline {
                    Rectangle().fill(Color.primary.opacity(0.75))
                        .frame(width: 1.5, height: 8)
                        .offset(x: min(max(geo.size.width * baseline - 0.75, 0), geo.size.width - 1.5))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 8)
    }
}

/// Non-color status cue.
private struct StatusMark: View {
    let summary: WidgetProviderSummary

    var body: some View {
        if summary.status != nil {
            Image(systemName: summary.freshness == .stale && summary.status == WidgetContent.staleStatus ? "clock" : "exclamationmark.triangle.fill")
                .font(.system(size: 9))
                .foregroundStyle(Brand.amber)
        }
    }
}

private struct Footer: View {
    let entry: OverviewEntry

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if entry.state == .sample {
                    Text("Sample")
                } else if let last = entry.lastSuccessAt {
                    Text("Updated \(UsagePresentation.ageText(last, now: entry.date))")
                        .invalidatableContent()
                }
            }
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            Spacer(minLength: 0)
            if entry.state != .sample {
                // Runs in the app's process (RefreshUsageIntent); the widget itself never fetches.
                // A Toggle, not a Button: WidgetKit shows a toggle's "on" look the moment it is
                // tapped and keeps it until the timeline reloads, so it doubles as "refreshing".
                Toggle(isOn: false, intent: RefreshUsageIntent()) { Text("Refresh") }
                    .toggleStyle(RefreshToggleStyle())
                    .accessibilityLabel(Text("Refresh"))
                    .accessibilityRemoveTraits(.isToggle)
                    .accessibilityAddTraits(.isButton)
            }
        }
    }
}

/// Off: a quiet refresh icon. On (tapped, refresh running): turned and filled with the accent color.
private struct RefreshToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let running = configuration.isOn
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 10, weight: running ? .bold : .semibold))
            .foregroundStyle(running ? AnyShapeStyle(Brand.background) : AnyShapeStyle(.secondary))
            .rotationEffect(.degrees(running ? 180 : 0))
            .frame(width: 18, height: 18)
            .background(Circle().fill(Brand.mint).opacity(running ? 1 : 0))
            .scaleEffect(running ? 1.15 : 1)
            .animation(.spring(duration: 0.35, bounce: 0.4), value: running)
            // Larger tap area than the icon, without making the footer taller.
            .frame(width: 40, height: 26, alignment: .bottomTrailing)
            .contentShape(Rectangle())
            .padding(.top, -10)
    }
}

// MARK: Ring layouts

/// Headline-or-given window as a ring with the remaining percent inside.
private struct WidgetRing: View {
    let window: UsageWindow?
    let now: Date
    let size: CGFloat

    var body: some View {
        GaugeRing(fraction: UsagePresentation.remainingFraction(window),
                  color: UsagePresentation.barSeverity(window, now: now).brandColor,
                  baseline: PaceCalculator.pace(window, now: now).map { $0.expectedRemainingPercent / 100 },
                  lineWidth: max(size / 10, 3.5), accentable: true) {
            Text(UsagePresentation.remainingText(window))
                .font(.system(size: size * 0.26, weight: .semibold).monospacedDigit())
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .padding(.horizontal, size * 0.12)
                .contentTransition(.numericText())
                .invalidatableContent()
        }
        .frame(width: size, height: size)
    }
}

/// Ring layouts: provider name on top, alias below ("Default" when the account has none).
private struct AccountName: View {
    let summary: WidgetProviderSummary
    var compact = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ProviderDot(provider: summary.provider, size: 5)
                Text(summary.provider.displayName)
                    .font(.system(size: compact ? 9 : 11, weight: .semibold)).lineLimit(1)
                StatusMark(summary: summary)
            }
            Text(summary.alias ?? String(localized: "Default"))
                .font(.system(size: compact ? 8 : 10)).foregroundStyle(Brand.secondaryText).lineLimit(1)
        }
    }
}

/// Small: one ring per account (2×2); a single account shows its short and long windows.
private struct SmallRingView: View {
    let entry: OverviewEntry

    var body: some View {
        VStack(spacing: 4) {
            if entry.summaries.count == 1, let s = entry.summaries.first {
                AccountName(summary: s)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    ForEach(s.shownWindows, id: \.id) { slot in
                        LabeledRing(window: slot.window, fallback: slot.fallback, now: entry.date, size: 56)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(rowLabel(s, now: entry.date))
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 4) {
                    ForEach(entry.summaries, id: \.key) { s in
                        VStack(spacing: 2) {
                            WidgetRing(window: s.headline, now: entry.date, size: 36)
                            AccountName(summary: s, compact: true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(rowLabel(s, now: entry.date))
                    }
                }
            }
            Spacer(minLength: 0)
            Footer(entry: entry)
        }
        .widgetURL(DeepLink.dashboard.url)
    }
}

private struct LabeledRing: View {
    let window: UsageWindow?
    let fallback: String
    let now: Date
    let size: CGFloat

    var body: some View {
        VStack(spacing: 2) {
            WidgetRing(window: window, now: now, size: size)
            Text(window.map(UsagePresentation.kindLabel) ?? fallback)
                .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// Medium: a column per account; two rings each for up to 2 accounts, one ring otherwise.
private struct MediumRingView: View {
    let entry: OverviewEntry

    var body: some View {
        let roomy = entry.summaries.count <= 2
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(entry.summaries, id: \.key) { s in
                    Link(destination: DeepLink.connection(s.provider, s.connectionId).url) {
                        VStack(spacing: 4) {
                            AccountName(summary: s, compact: !roomy)
                            if roomy {
                                HStack(spacing: 8) {
                                    ForEach(s.shownWindows, id: \.id) { slot in
                                        LabeledRing(window: slot.window, fallback: slot.fallback, now: entry.date, size: 56)
                                    }
                                }
                            } else {
                                LabeledRing(window: s.headline, fallback: String(localized: "Long-term"), now: entry.date, size: 52)
                                if let short = s.short, s.headline?.id != short.id {
                                    Text("\(UsagePresentation.kindLabel(short)) \(UsagePresentation.remainingText(short))")
                                        .font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(rowLabel(s, now: entry.date))
                    }
                }
            }
            Spacer(minLength: 0)
            Footer(entry: entry)
        }
    }
}

/// A window slot drawn in the widget.
private struct WindowSlot {
    let id: String
    let window: UsageWindow?
    let fallback: String
}

private extension WidgetProviderSummary {
    /// Only the windows this account actually has (Grok has no 5-hour limit), so a missing one
    /// takes no space. With none at all, one empty slot keeps the account visible ("—").
    var shownWindows: [WindowSlot] {
        var slots: [WindowSlot] = []
        if let short { slots.append(WindowSlot(id: short.id, window: short, fallback: String(localized: "5-hour"))) }
        if let long, long.id != short?.id {
            slots.append(WindowSlot(id: long.id, window: long, fallback: String(localized: "Long-term")))
        }
        return slots.isEmpty ? [WindowSlot(id: "none", window: nil, fallback: String(localized: "Long-term"))] : slots
    }
}

private struct MessageView: View {
    let text: String

    var body: some View {
        VStack(spacing: 6) {
            BrandMark(size: 28)
            Text(text).font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
    }
}

private func rowLabel(_ s: WidgetProviderSummary, now: Date) -> String {
    var parts = [s.title, String(localized: "\(s.headlineLabel) \(UsagePresentation.remainingText(s.headline)) remaining")]
    if let pace = UsagePresentation.paceText(PaceCalculator.pace(s.headline, now: now)) { parts.append(pace) }
    if let status = s.status { parts.append(status) }
    return parts.joined(separator: ", ")
}

#Preview(as: .systemMedium) {
    OverviewWidget()
} timeline: {
    OverviewEntry.sample(.now)
}
