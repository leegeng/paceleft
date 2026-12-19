import Foundation

/// Installs and removes PaceLeft as Claude Code's status line, for the command-line tool and the
/// menu bar app alike. Every write backs up the settings file first; nothing else in the file
/// changes except `statusLine` (key order and indentation may, see `ClaudeSettingsEditor`).
public struct ClaudeStatusLineInstaller: Sendable {
    public let files: ClaudeStatusLineFiles
    public let collectorDirectory: URL

    public init(files: ClaudeStatusLineFiles, collectorDirectory: URL) {
        self.files = files
        self.collectorDirectory = collectorDirectory
    }

    public init(store: ObservationStore, settings: URL = ClaudeStatusLineFiles.defaultSettings()) {
        self.init(files: ClaudeStatusLineFiles(settings: settings, collectorDirectory: store.directory),
                  collectorDirectory: store.directory)
    }

    public enum State: Equatable, Sendable {
        /// No status line, or one that isn't PaceLeft's.
        case notInstalled(hasOtherStatusLine: Bool)
        /// PaceLeft's, running `executable`; `chains` when a previous status line still runs.
        case installed(executable: String, chains: Bool)
        /// Settings exist but aren't a JSON object.
        case unreadable
    }

    /// What install or uninstall would change, for the user to see before agreeing.
    public struct Preview: Equatable, Sendable {
        public var settingsPath: String
        /// `statusLine` now and after, as pretty JSON ("(none)" when absent).
        public var before: String
        public var after: String
        public var hadPrevious: Bool
    }

    public func state() -> State {
        let current = try? Data(contentsOf: files.settings)
        guard let object = try? ClaudeSettingsEditor.parse(current) else { return .unreadable }
        let line = object["statusLine"]
        guard ClaudeSettingsEditor.isOurs(line), let command = (line as? [String: Any])?["command"] as? String else {
            return .notInstalled(hasOtherStatusLine: line != nil)
        }
        let chains = ClaudeSettingsEditor.previousCommand(try? Data(contentsOf: files.previous)) != nil
        return .installed(executable: ClaudeSettingsEditor.executable(fromCommand: command) ?? command, chains: chains)
    }

    /// PaceLeft was installed and not removed with `uninstall`, but the status line is no longer
    /// PaceLeft's: another tool or the user replaced or removed it, so Claude stops reaching us.
    public func wasReplaced() -> Bool {
        guard case .notInstalled = state() else { return false }
        return FileManager.default.fileExists(atPath: files.previous.path)
    }

    /// Stops reporting a replacement without touching Claude Code's settings. The saved previous
    /// status line moves to the backups folder.
    public func forgetReplaced() throws {
        guard wasReplaced() else { return }
        try backupPrevious(label: "forgotten")
        try FileManager.default.removeItem(at: files.previous)
    }

    public func previewInstall(executable: String) throws -> Preview {
        let current = try? Data(contentsOf: files.settings)
        if case .installed = state() {
            let after = try ClaudeSettingsEditor.retarget(settings: current, executable: executable)
            return Preview(settingsPath: files.settings.path, before: try Self.statusLineText(current),
                           after: try Self.statusLineText(after), hadPrevious: false)
        }
        let plan = try ClaudeSettingsEditor.planInstall(settings: current, executable: executable)
        return Preview(settingsPath: files.settings.path, before: try Self.statusLineText(current),
                       after: try Self.statusLineText(plan.settings), hadPrevious: plan.hadPrevious)
    }

    public func previewUninstall() throws -> Preview {
        let current = try? Data(contentsOf: files.settings)
        let restored = try ClaudeSettingsEditor.planUninstall(settings: current, previous: try? Data(contentsOf: files.previous))
        return Preview(settingsPath: files.settings.path, before: try Self.statusLineText(current),
                       after: try Self.statusLineText(restored), hadPrevious: true)
    }

    /// Sets PaceLeft as the status line. When it already is, only points it at `executable`
    /// (the saved previous status line stays). Returns the backup path, if a settings file existed.
    @discardableResult
    public func install(executable: String, label: String = "install") throws -> URL? {
        let current = try? Data(contentsOf: files.settings)
        if case .installed(let installed, _) = state() {
            guard installed != executable else { return nil }
            let data = try ClaudeSettingsEditor.retarget(settings: current, executable: executable)
            let backup = try backup(current, label: "retarget")
            try writeSettings(data)
            return backup
        }
        let plan = try ClaudeSettingsEditor.planInstall(settings: current, executable: executable)
        let backup = try backup(current, label: label)
        // Installing again after a replacement: the line saved last time is kept in the backups.
        try backupPrevious(label: "previous")
        try FileManager.default.createDirectory(at: collectorDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try plan.previous.write(to: files.previous, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: files.previous.path)
        try writeSettings(plan.settings)
        return backup
    }

    /// Puts the previous status line back. Refuses when the current one isn't PaceLeft's.
    @discardableResult
    public func uninstall(label: String = "uninstall") throws -> URL? {
        let current = try? Data(contentsOf: files.settings)
        let restored = try ClaudeSettingsEditor.planUninstall(settings: current, previous: try? Data(contentsOf: files.previous))
        let backup = try backup(current, label: label)
        try writeSettings(restored)
        try? FileManager.default.removeItem(at: files.previous)
        return backup
    }

    // MARK: Files

    private func backupPrevious(label: String) throws {
        guard let saved = try? Data(contentsOf: files.previous) else { return }
        _ = try backup(saved, label: label, prefix: "claude-statusline")
    }

    private func backup(_ current: Data?, label: String, prefix: String = "claude-settings") throws -> URL? {
        guard let current else { return nil }
        let fm = FileManager.default
        try fm.createDirectory(at: files.backupDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        var url = files.backupDirectory.appendingPathComponent("\(prefix)-\(stamp)-\(label).json")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = files.backupDirectory.appendingPathComponent("\(prefix)-\(stamp)-\(label)-\(n).json")
            n += 1
        }
        try current.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    private func writeSettings(_ data: Data) throws {
        let fm = FileManager.default
        let permissions = (try? fm.attributesOfItem(atPath: files.settings.path)[.posixPermissions]) ?? NSNumber(value: 0o644)
        try fm.createDirectory(at: files.settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: files.settings, options: .atomic)
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: files.settings.path)
    }

    static func statusLineText(_ settings: Data?) throws -> String {
        let object = try ClaudeSettingsEditor.parse(settings)
        guard let line = object["statusLine"] else { return "(none)" }
        let data = try JSONSerialization.data(withJSONObject: line, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        return String(decoding: data, as: UTF8.self)
    }
}

extension ClaudeSettingsEditor {
    /// The executable path in a command written by `command(executable:)`.
    public static func executable(fromCommand command: String) -> String? {
        let suffix = " claude-statusline"
        guard command.hasPrefix("'"), command.hasSuffix(suffix) else { return nil }
        let quoted = String(command.dropLast(suffix.count))
        guard quoted.count >= 2, quoted.hasSuffix("'") else { return nil }
        return String(quoted.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
    }

    /// Points an installed PaceLeft status line at another executable, keeping its other keys.
    public static func retarget(settings: Data?, executable: String) throws -> Data {
        var object = try parse(settings)
        guard var line = object["statusLine"] as? [String: Any], isOurs(line) else { throw EditError.notInstalled }
        line["command"] = command(executable: executable)
        object["statusLine"] = line
        return try encode(object)
    }
}
