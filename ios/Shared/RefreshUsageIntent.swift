import AppIntents

/// The widget's refresh button.
///
/// Conforms to `LiveActivityIntent` so the system runs `perform()` in the app's process (launched in
/// the background if needed), not in the widget extension. The app stays the only
/// process that writes the cache and history. The app sets `handler` at startup; in the widget extension it stays nil and `perform()` does nothing.
/// WidgetKit reloads the widget's timeline after `perform()` returns.
struct RefreshUsageIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Refresh Usage"
    static let description = IntentDescription("Reads the latest usage for your accounts.")
    static let isDiscoverable = false

    @MainActor static var handler: (@MainActor () async -> Void)?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await Self.handler?()
        return .result()
    }
}
