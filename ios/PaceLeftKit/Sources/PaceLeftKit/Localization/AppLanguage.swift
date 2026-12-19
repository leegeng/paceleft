import Foundation

/// UI language of the shared module's texts (status, times, baseline, errors).
///
/// Follows the host app's resolved localization (`Bundle.main.preferredLocalizations`), so the
/// module always speaks the same language as the app or widget UI: Korean for Korean users,
/// English for English users and for every language the app does not support.
public enum AppLanguage: String, Sendable, CaseIterable {
    case en, ko

    /// Pins the language for a scope (tests, previews). nil follows the app.
    @TaskLocal public static var override: AppLanguage?

    public static var current: AppLanguage {
        if let override { return override }
        return resolve(Bundle.main.preferredLocalizations.first)
    }

    /// Maps a localization identifier ("ko", "ko-KR", "en", "ja" …) to a supported language.
    public static func resolve(_ identifier: String?) -> AppLanguage {
        guard let identifier else { return .en }
        return identifier.lowercased().hasPrefix("ko") ? .ko : .en
    }
}

/// Picks the text for the current language. English is the fallback for unsupported languages.
@inline(__always)
func L(_ en: String, _ ko: String) -> String {
    AppLanguage.current == .ko ? ko : en
}
