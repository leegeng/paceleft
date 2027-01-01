import Foundation

/// The widget's part of the diagnostics log: one JSON event per line, in one file per UTC day next to
/// the app's log.
///
/// The app rewrites its own file as a whole, so a second process writing there could drop events. The
/// widget therefore only ever appends here, one `write` per event on an `O_APPEND` descriptor, which
/// needs no lock even when iOS runs two timelines at once. Only the app removes files, and only whole
/// days that are too old to be shown.
public struct WidgetDiagnosticsLog: Sendable {
    /// Longer than the longest period Diagnostics shows (7 days).
    static let keptFor: TimeInterval = 8 * 86_400
    private static let prefix = "diagnostics-widget-v1-"
    private static let suffix = ".jsonl"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// nil when the group is not provisioned.
    public static func appGroup(_ identifier: String) -> WidgetDiagnosticsLog? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier).map(WidgetDiagnosticsLog.init)
    }

    public func append(_ event: DiagnosticEvent) {
        guard let json = try? DiagnosticsLog.encoder.encode(event) else { return }
        // The newline comes first, so a line cut short by a crash can't swallow this one.
        let line = Data("\n".utf8) + json
        let fd = open(fileURL(for: event.at).path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    /// Oldest first. Lines that can't be read are left out.
    func events() -> [DiagnosticEvent] {
        files().flatMap { file -> [DiagnosticEvent] in
            guard let data = try? Data(contentsOf: file) else { return [] }
            return data.split(separator: UInt8(ascii: "\n")).compactMap {
                try? DiagnosticsLog.decoder.decode(DiagnosticEvent.self, from: Data($0))
            }
        }
    }

    /// App only.
    func prune(now: Date) {
        let oldest = fileURL(for: now.addingTimeInterval(-Self.keptFor)).lastPathComponent
        for file in files() where file.lastPathComponent < oldest { try? FileManager.default.removeItem(at: file) }
    }

    /// App only.
    func clear() {
        for file in files() { try? FileManager.default.removeItem(at: file) }
    }

    func fileURL(for date: Date) -> URL {
        directory.appendingPathComponent(Self.prefix + Self.day(date) + Self.suffix)
    }

    static func day(_ date: Date) -> String {
        String(date.formatted(.iso8601).prefix(10))
    }

    private func files() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(Self.prefix) && $0.hasSuffix(Self.suffix) }.sorted()
            .map { directory.appendingPathComponent($0) }
    }
}
