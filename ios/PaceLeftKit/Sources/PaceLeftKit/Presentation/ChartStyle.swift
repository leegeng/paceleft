import Foundation

/// How a quota window is drawn in the app and the widget. A display preference only.
public enum ChartStyle: String, CaseIterable, Sendable {
    /// Open circular gauge (default).
    case ring
    /// Horizontal bar.
    case bar

    public static let `default`: ChartStyle = .ring
    public static let defaultsKey = "chartStyle"

    /// Reads the shared preference; unknown or missing values give the default.
    public static func load(from defaults: UserDefaults?) -> ChartStyle {
        defaults?.string(forKey: defaultsKey).flatMap(ChartStyle.init(rawValue:)) ?? .default
    }

    public func save(to defaults: UserDefaults?) {
        defaults?.set(rawValue, forKey: Self.defaultsKey)
    }

    /// The App Group's defaults when configured (shared by app and widget), else the process's own.
    public static func sharedDefaults(appGroup: String?) -> UserDefaults {
        if let appGroup, !appGroup.isEmpty,
           FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) != nil,
           let defaults = UserDefaults(suiteName: appGroup) {
            return defaults
        }
        return .standard
    }
}
