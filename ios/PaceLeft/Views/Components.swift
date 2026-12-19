import PaceLeftKit
import SwiftUI

/// One quota window: label, remaining percent, bar of what is left, reset countdown.
struct MeterRow: View {
    let window: UsageWindow?
    let title: String
    let now: Date

    var body: some View {
        let severity = UsagePresentation.severity(window)
        let pace = PaceCalculator.pace(window, now: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(UsagePresentation.remainingText(window))
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(severity == .unknown ? .secondary : .primary)
                Text("left").font(.caption).foregroundStyle(.secondary)
            }
            // Color carries the pace (red: faster than the baseline, green: within it); the fill ending
            // left of the tick says the same without color.
            RemainingBar(fraction: UsagePresentation.remainingFraction(window),
                         color: UsagePresentation.barSeverity(window, now: now).brandColor,
                         baseline: pace.map { $0.expectedRemainingPercent / 100 })
            if let reset = UsagePresentation.resetText(window?.resetsAt, now: now) {
                Text(reset).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String { meterAccessibilityText(window: window, title: title, now: now) }
}

/// Ring form of `MeterRow`: gauge with the remaining percent inside, label and reset below.
struct RingMeter: View {
    let window: UsageWindow?
    let title: String
    let now: Date
    var size: CGFloat = 96

    var body: some View {
        let pace = PaceCalculator.pace(window, now: now)
        VStack(spacing: 6) {
            GaugeRing(fraction: UsagePresentation.remainingFraction(window),
                      color: UsagePresentation.barSeverity(window, now: now).brandColor,
                      baseline: pace.map { $0.expectedRemainingPercent / 100 },
                      lineWidth: size / 11) {
                VStack(spacing: 0) {
                    Text(UsagePresentation.remainingText(window))
                        .font(.system(size: size * 0.24, weight: .semibold).monospacedDigit())
                        .foregroundStyle(UsagePresentation.severity(window) == .unknown ? .secondary : .primary)
                        .minimumScaleFactor(0.6)
                    Text("left").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            if let reset = UsagePresentation.resetText(window?.resetsAt, now: now) {
                Text(reset).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meterAccessibilityText(window: window, title: title, now: now))
    }
}

func meterAccessibilityText(window: UsageWindow?, title: String, now: Date) -> String {
    var parts = [String(localized: "\(title) \(UsagePresentation.remainingText(window)) remaining")]
    if let reset = UsagePresentation.resetText(window?.resetsAt, now: now) { parts.append(reset) }
    if let pace = UsagePresentation.paceText(PaceCalculator.pace(window, now: now)) { parts.append(pace) }
    return parts.joined(separator: ", ")
}

struct RemainingBar: View {
    let fraction: Double?
    let color: Color
    /// Remaining share an even pace would leave now (0…1); drawn as a tick.
    var baseline: Double? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.track).frame(height: 6)
                if let fraction {
                    Capsule().fill(color).frame(width: max(geo.size.width * fraction, fraction > 0 ? 4 : 0), height: 6)
                }
                if let baseline {
                    Rectangle()
                        .fill(Color.primary.opacity(0.7))
                        .frame(width: 2, height: 12)
                        .offset(x: min(max(geo.size.width * baseline - 1, 0), geo.size.width - 2))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

struct StatusBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }
}

extension ProviderState {
    var statusTint: Color {
        switch status {
        case .ok: Brand.secondaryText
        case .error: Brand.critical
        }
    }
}

extension View {
    /// PaceLeft card: brand surface, soft hairline in dark mode.
    func brandCard(cornerRadius: CGFloat = 18) -> some View {
        background(Brand.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 1))
    }

    /// Lists on the brand background with surface-colored rows.
    func brandList() -> some View {
        scrollContentBackground(.hidden).background(Brand.background)
    }
}
