import PaceLeftKit
import Foundation

/// Reads the plan's limits with Claude Code's own `/usage` command in print mode, which the CLI
/// answers itself: no model request, so no usage. Unlike the status line it covers all use of the
/// account, including `claude -p` and the desktop app. Credentials are never read.
public enum ClaudeCLIUsage {
    public enum Failure: Error, Equatable, Sendable {
        case notFound
        case timedOut
        /// Older than `minimumVersion`, or the version couldn't be read. `/usage` was not run.
        case unsupportedVersion
        /// This CLI version sent `/usage` to a model. It isn't run again until the version changes.
        case usedModel
        case exited(Int32)
        /// The output had no plan limits, e.g. signed out or an account without a subscription.
        case noLimits
    }

    /// The oldest version `/usage` was checked with. One that doesn't know it in print mode might
    /// send it to a model as a prompt.
    static let minimumVersion = [2, 1, 353]

    static let versionArguments = ["--version"]
    /// No session file, hooks, MCP servers or tools.
    public static let arguments = [
        "-p", "/usage", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
        "--strict-mcp-config", "--tools", "", "--settings", #"{"disableAllHooks":true}"#,
    ]

    /// One read: check the version, run, normalize and store. On failure nothing is stored and the
    /// last observation stays.
    @discardableResult
    public static func collectOnce(claudePath: String, store: ObservationStore, timeout: TimeInterval = 30,
                                   now: @Sendable () -> Date = { Date() }) async throws -> UsageSnapshot {
        try store.ensureDirectory()
        let version = String(decoding: try await run(claudePath, versionArguments, store, timeout).output, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSupported(version) else { throw Failure.unsupportedVersion }
        let blockedURL = store.directory.appendingPathComponent("claude-usage-blocked-version")
        if (try? String(contentsOf: blockedURL, encoding: .utf8)) == version { throw Failure.usedModel }

        let (output, status) = try await run(claudePath, arguments, store, timeout)
        if usedModel(output) {
            try store.write(Data(version.utf8), to: blockedURL)
            throw Failure.usedModel
        }
        guard status == 0 else { throw Failure.exited(status) }
        guard let usage = try? CompanionNormalizer.claudeUsage(output) else { throw Failure.noLimits }
        let at = now()
        let account = await ClaudeCLIAccount.current(claudePath: claudePath, store: store)
        let snapshot = ObservationStore.snapshot(.claude, usage, at: at, account: account)
        try store.record(snapshot, origin: .cliUsage)
        return snapshot
    }

    private static func run(_ path: String, _ arguments: [String], _ store: ObservationStore,
                            _ timeout: TimeInterval) async throws(Failure) -> (output: Data, status: Int32) {
        do {
            return try await CLIProcess.run(path, arguments, in: store.directory, timeout: timeout)
        } catch {
            switch error {
            case .notLaunched: throw .notFound
            case .timedOut: throw .timedOut
            }
        }
    }

    /// `text` is `claude --version` output, e.g. "2.1.353 (Claude Code)".
    static func isSupported(_ text: String) -> Bool {
        let parts = (text.split(separator: " ").first ?? "").split(separator: ".").map { Int($0) }
        guard parts.count == 3, !parts.contains(nil) else { return false }
        return !parts.compactMap { $0 }.lexicographicallyPrecedes(minimumVersion)
    }

    /// Whether the run reported a model turn or a cost.
    static func usedModel(_ output: Data) -> Bool {
        output.split(separator: 0x0A).contains { line in
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  event["type"] as? String == "result" else { return false }
            return ["num_turns", "total_cost_usd"].contains { ((event[$0] as? NSNumber)?.doubleValue ?? 0) > 0 }
        }
    }
}
