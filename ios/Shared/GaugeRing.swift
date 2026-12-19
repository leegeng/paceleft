import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Open circular gauge (270°, gap at the bottom), shared by the app and the widget.
/// The arc fill is what is *left* (like the bar); the tick marks the even-pace baseline.
struct GaugeRing<Center: View>: View {
    let fraction: Double?
    let color: Color
    /// Remaining share an even pace would leave now (0…1).
    var baseline: Double? = nil
    var lineWidth: CGFloat = 6
    /// Widgets tint the fill in accented rendering modes.
    var accentable = false
    @ViewBuilder var center: () -> Center

    private static var sweep: Double { 0.75 }
    /// Arc start, clockwise from 3 o'clock: 135° is the bottom-left end.
    private static var startAngle: Double { 135 }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let radius = (side - lineWidth) / 2
            ZStack {
                arc(to: Self.sweep).stroke(Brand.track, style: stroke)
                if let fraction {
                    let f = min(max(fraction, 0), 1)
                    fill(arc(to: Self.sweep * f).stroke(color, style: stroke))
                }
                if let baseline {
                    let angle = Self.startAngle + 360 * Self.sweep * min(max(baseline, 0), 1)
                    let rad = angle * .pi / 180
                    Capsule()
                        .fill(Color.primary.opacity(0.75))
                        .frame(width: max(lineWidth / 3, 1.5), height: lineWidth + 6)
                        .rotationEffect(.degrees(angle - 90))
                        .position(x: geo.size.width / 2 + radius * cos(rad), y: geo.size.height / 2 + radius * sin(rad))
                }
                center()
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private var stroke: StrokeStyle { StrokeStyle(lineWidth: lineWidth, lineCap: .round) }

    private func arc(to end: Double) -> some Shape {
        Circle()
            .inset(by: lineWidth / 2)
            .trim(from: 0, to: end)
            .rotation(.degrees(Self.startAngle))
    }

    @ViewBuilder private func fill(_ view: some View) -> some View {
        if accentable { view.widgetAccentableIfAvailable() } else { view }
    }
}

private extension View {
    @ViewBuilder func widgetAccentableIfAvailable() -> some View {
        #if canImport(WidgetKit)
        self.widgetAccentable()
        #else
        self
        #endif
    }
}
