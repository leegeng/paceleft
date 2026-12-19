import PaceLeftKit
import Foundation

/// Claude Code runs the configured status line command with session JSON on stdin and shows its
/// stdout. PaceLeft's command keeps only `rate_limits` (via `CompanionNormalizer`), then runs the
/// user's previous status line command, if any, with the same stdin so their line stays the same.
public enum ClaudeStatusLine {
    /// Records the observation. Never throws: the status line must keep working whatever happens.
    @discardableResult
    public static func capture(_ input: Data, store: ObservationStore, account: MacAccount? = nil,
                               now: Date = Date()) -> UsageSnapshot? {
        guard let usage = try? CompanionNormalizer.claudeStatusLine(input) else { return nil }
        let snapshot = ObservationStore.snapshot(.claude, usage, at: now, account: account)
        _ = try? store.record(snapshot, origin: .statusLine)
        return snapshot
    }

    /// Line shown when the user had no status line before.
    public static func defaultLine(_ snapshot: UsageSnapshot?) -> String {
        guard let snapshot else { return "PaceLeft" }
        let parts = [("5h", snapshot.primary(.shortTerm)), ("wk", snapshot.primary(.weekly))]
            .compactMap { label, w in w?.usedPercent.map { "\(label) \(Int($0.rounded()))% used" } }
        return parts.isEmpty ? "PaceLeft" : "PaceLeft · " + parts.joined(separator: " · ")
    }

    /// Runs the previous status line command with the same stdin and returns its stdout.
    public static func runPrevious(command: String, input: Data, timeout: TimeInterval = 5) -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return Data() }
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()

        let reader = stdout.fileHandleForReading
        let deadline = Date().addingTimeInterval(timeout)
        let collected = OutputBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            collected.set(reader.readDataToEndOfFile())
            group.leave()
        }
        if group.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut {
            process.terminate()
            return Data()
        }
        process.waitUntilExit()
        return collected.get()
    }

    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func set(_ d: Data) { lock.withLock { data = d } }
        func get() -> Data { lock.withLock { data } }
    }
}

// MARK: - Settings installer

/// Edits `statusLine` in Claude Code's user settings. Every other key is kept as is. The previous
/// `statusLine` value is saved in the collector's directory and put back by `uninstall`.
public enum ClaudeSettingsEditor {
    static let marker = "paceleft-collector"

    public enum EditError: Error, Equatable, Sendable {
        case settingsNotAnObject
        case notInstalled
        case modifiedSinceInstall
    }

    public struct InstallPlan: Sendable {
        /// New settings JSON.
        public var settings: Data
        /// Previous `statusLine` value as JSON (`null` when there was none).
        public var previous: Data
        public var hadPrevious: Bool
        public var alreadyInstalled: Bool
    }

    public static func command(executable: String) -> String {
        "'\(executable.replacingOccurrences(of: "'", with: "'\\''"))' claude-statusline"
    }

    public static func isOurs(_ statusLine: Any?) -> Bool {
        guard let object = statusLine as? [String: Any], let command = object["command"] as? String else { return false }
        return command.contains(marker) && command.hasSuffix(" claude-statusline")
    }

    public static func planInstall(settings: Data?, executable: String) throws -> InstallPlan {
        var object = try parse(settings)
        let existing = object["statusLine"]
        if isOurs(existing) {
            return InstallPlan(settings: try encode(object), previous: Data("null".utf8),
                               hadPrevious: false, alreadyInstalled: true)
        }
        var line: [String: Any] = ["type": "command", "command": command(executable: executable)]
        if let previous = existing as? [String: Any], let padding = previous["padding"] { line["padding"] = padding }
        object["statusLine"] = line
        let previousData = try existing.map { try JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys]) }
            ?? Data("null".utf8)
        return InstallPlan(settings: try encode(object), previous: previousData,
                           hadPrevious: existing != nil, alreadyInstalled: false)
    }

    /// Restores the saved `statusLine`. Refuses if the current one isn't PaceLeft's, so a change
    /// the user made after installing is never overwritten.
    public static func planUninstall(settings: Data?, previous: Data?) throws -> Data {
        var object = try parse(settings)
        guard object["statusLine"] != nil else { throw EditError.notInstalled }
        guard isOurs(object["statusLine"]) else { throw EditError.modifiedSinceInstall }
        let restored = try previous.flatMap { try JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
        if let restored, !(restored is NSNull) {
            object["statusLine"] = restored
        } else {
            object.removeValue(forKey: "statusLine")
        }
        return try encode(object)
    }

    /// Previous status line command to chain to, from the saved value.
    public static func previousCommand(_ previous: Data?) -> String? {
        guard let previous,
              let object = try? JSONSerialization.jsonObject(with: previous, options: .fragmentsAllowed) as? [String: Any],
              object["type"] as? String == "command",
              let command = object["command"] as? String, !command.isEmpty,
              !command.contains(marker) else { return nil }
        return command
    }

    static func parse(_ data: Data?) throws -> [String: Any] {
        guard let data, !data.isEmpty else { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EditError.settingsNotAnObject
        }
        return object
    }

    static func encode(_ object: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }
}

/// File locations for the installer.
public struct ClaudeStatusLineFiles: Sendable {
    public var settings: URL
    public var previous: URL
    public var backupDirectory: URL

    public init(settings: URL, collectorDirectory: URL) {
        self.settings = settings
        previous = collectorDirectory.appendingPathComponent("claude-statusline-previous.json")
        backupDirectory = collectorDirectory.appendingPathComponent("backups", isDirectory: true)
    }

    /// `$CLAUDE_CONFIG_DIR/settings.json`, else `~/.claude/settings.json`.
    public static func defaultSettings(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("settings.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }
}
