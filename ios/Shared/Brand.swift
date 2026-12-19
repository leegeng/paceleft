import PaceLeftKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// PaceLeft visual system. Shared by the app, the widget
/// and the Mac menu bar app (mac/PaceLeftCollector links this file).
///
/// Two separate semantic layers:
/// - Status colors (remaining level, pace, errors) — always paired with numbers or words.
/// - Provider identity colors — only a small marker next to the name, never a status.
enum Brand {
    // Surfaces: graphite in dark mode, cool light grey in light mode.
    static let background = dynamic(light: 0xF2F4F7, dark: 0x141820)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x202631)
    static let track = dynamic(light: 0xE3E7EE, dark: 0x323A47)
    static let hairline = dynamic(light: 0xE6E9EF, dark: 0x2B3240)
    static let secondaryText = dynamic(light: 0x5B6472, dark: 0xACB5C2)

    // Brand / status. Light values are darkened for contrast on white.
    static let mint = dynamic(light: 0x0E9F80, dark: 0x65DFC2)
    static let amber = dynamic(light: 0xD9652A, dark: 0xFF9F67)
    static let indigo = dynamic(light: 0x4F62D9, dark: 0x9DAEFF)
    static let critical = dynamic(light: 0xD63B3B, dark: 0xFF7776)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        #if canImport(UIKit)
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
        #else
        Color(NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
        #endif
    }
}

#if canImport(UIKit)
extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
#else
extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
#endif

extension UsagePresentation.Severity {
    /// Remaining level: healthy mint, attention amber, low critical.
    var brandColor: Color {
        switch self {
        case .normal: Brand.mint
        case .warning: Brand.amber
        case .critical: Brand.critical
        case .unknown: Brand.secondaryText
        }
    }
}

extension UsagePace.Status {
    var brandColor: Color {
        switch self {
        case .over: Brand.critical
        case .onTrack, .under: Brand.mint
        }
    }
}

extension Provider {
    /// Identity marker only (separate from status colors).
    var brandColor: Color {
        switch self {
        case .claude: Brand.amber
        case .codex: Brand.mint
        case .grok: Brand.indigo
        }
    }
}

/// The PaceLeft mark: three rounded gauge tracks at different levels.
struct BrandMark: View {
    var size: CGFloat = 24

    var body: some View {
        let w = size * 0.24, gap = size * 0.1
        HStack(alignment: .bottom, spacing: gap) {
            track(fill: 0.6, color: Brand.amber, width: w)
            track(fill: 0.88, color: Brand.mint, width: w)
            track(fill: 0.4, color: Brand.indigo, width: w)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func track(fill: CGFloat, color: Color, width: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            Capsule().fill(Brand.track)
            Capsule().fill(color).frame(height: size * fill)
        }
        .frame(width: width, height: size)
    }
}

/// Small provider identity dot shown before a provider name.
struct ProviderDot: View {
    let provider: Provider
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(provider.brandColor).frame(width: size, height: size).accessibilityHidden(true)
    }
}
