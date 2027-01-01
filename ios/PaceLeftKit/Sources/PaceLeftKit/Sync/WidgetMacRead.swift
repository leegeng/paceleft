import Foundation

/// How the widget's iCloud read during a timeline run ended. Used only for local diagnostics.
public enum WidgetReadOutcome: String, Codable, Sendable, CaseIterable {
    case succeeded
    case timedOut   // gave up at the widget's own time limit
    case failed
    case skipped    // no account turned on, or no iCloud in this build
}

/// The widget's iCloud read: what the Macs last sent, and how the read ended.
public struct WidgetMacRead: Sendable {
    /// nil unless the read succeeded: then the cached values are shown.
    public var payloads: [CompanionPayload]?
    public var outcome: WidgetReadOutcome

    /// Gives up after `timeout` (the widget has a short time budget). Pass no source to skip the read.
    public static func run(from source: CompanionSource?, timeout: Duration) async -> WidgetMacRead {
        guard let source else { return WidgetMacRead(payloads: nil, outcome: .skipped) }
        return await withTaskGroup(of: WidgetMacRead.self) { tasks in
            tasks.addTask {
                do { return WidgetMacRead(payloads: try await source.fetchAll(), outcome: .succeeded) }
                catch { return WidgetMacRead(payloads: nil, outcome: .failed) }
            }
            tasks.addTask {
                do {
                    try await Task.sleep(for: timeout)
                    return WidgetMacRead(payloads: nil, outcome: .timedOut)
                } catch {
                    // iOS cancelled the timeline run before the limit.
                    return WidgetMacRead(payloads: nil, outcome: .failed)
                }
            }
            let first = await tasks.next() ?? WidgetMacRead(payloads: nil, outcome: .failed)
            tasks.cancelAll()
            return first
        }
    }
}
