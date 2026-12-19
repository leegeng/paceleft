import PaceLeftKit
import Foundation

/// Reads the plan's weekly limit with the Grok Build CLI's documented `grok usage --json`. The CLI
/// handles its own sign-in; PaceLeft never sees a credential. No model request is made.
public enum GrokCLIUsage {
    public enum Failure: Error, Equatable, Sendable {
        case notFound
        case timedOut
        /// Not signed in, or a CLI version or setup that can't report the plan's usage.
        case exited(Int32)
        /// The output wasn't readable or had no weekly limit.
        case noLimits
    }

    /// The only commands PaceLeft runs `grok` with: the limit, and which account it is.
    public static let arguments = ["usage", "--json"]
    public static let accountArguments = ["whoami", "--format", "json"]

    /// Finds `grok` on the usual install paths, which GUI apps don't inherit, and PATH.
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = ["\(home)/.local/bin/grok", "\(home)/.grok/bin/grok",
                          "/opt/homebrew/bin/grok", "/usr/local/bin/grok"]
        candidates += (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/grok" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// One read: run, normalize and store. Returns the stored snapshot; on failure nothing is
    /// stored and the last observation stays.
    @discardableResult
    public static func collectOnce(grokPath: String, store: ObservationStore, timeout: TimeInterval = 30,
                                   now: @Sendable () -> Date = { Date() }) async throws -> UsageSnapshot {
        try store.ensureDirectory()
        let output: Data, status: Int32
        do {
            (output, status) = try await CLIProcess.run(grokPath, arguments, in: store.directory, timeout: timeout)
        } catch {
            switch error {
            case .notLaunched: throw Failure.notFound
            case .timedOut: throw Failure.timedOut
            }
        }
        guard status == 0 else { throw Failure.exited(status) }
        guard let usage = try? CompanionNormalizer.grokUsage(output) else { throw Failure.noLimits }
        let at = now()
        let who = try? await CLIProcess.run(grokPath, accountArguments, in: store.directory, timeout: timeout)
        let account = store.account(who.flatMap { $0.status == 0 ? AccountIdentity.grokWhoami($0.output) : nil })
        let snapshot = ObservationStore.snapshot(.grok, usage, at: at, account: account)
        try store.record(snapshot, origin: .cliUsage)
        return snapshot
    }
}
