import PaceLeftKit
import Foundation

/// Which account the Claude Code CLI is signed in to, from `claude auth status --json`. The status
/// line JSON doesn't say. No model request; credentials are never read.
public enum ClaudeCLIAccount {
    /// Finds `claude` on the usual install paths and the login PATH.
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        candidates += (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/claude" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let arguments = ["auth", "status", "--json"]
    /// The status line runs often; the answer is reused this long.
    static let reuse: TimeInterval = 60

    private struct Cached: Codable {
        var account: MacAccount?
        var at: Date
    }

    /// The account for this process's environment (`CLAUDE_CONFIG_DIR` selects another sign-in).
    /// nil when signed out or it can't be told.
    public static func current(claudePath: String? = locate(), store: ObservationStore,
                               environment: [String: String] = ProcessInfo.processInfo.environment,
                               now: Date = Date()) async -> MacAccount? {
        guard let claudePath, (try? store.ensureDirectory()) != nil else { return nil }
        let url = store.cliAccountURL
        // The folder itself isn't written down, only its hash.
        let key = SubjectHasher(salt: Data("config-dir".utf8)).hash(environment["CLAUDE_CONFIG_DIR"] ?? "")
        let decoder = ObservationStore.decoder()
        func load() -> [String: Cached] {
            (try? Data(contentsOf: url)).flatMap { try? decoder.decode([String: Cached].self, from: $0) } ?? [:]
        }
        if let cached = load()[key], (0..<reuse).contains(now.timeIntervalSince(cached.at)) { return cached.account }
        guard let result = try? await CLIProcess.run(claudePath, arguments, in: store.directory, timeout: 5) else { return nil }
        let identity = AccountIdentity.claudeAuthStatus(result.output)
        // One lock for both, so an id made with a salt that was just replaced is never cached.
        return try? store.withLock {
            let account = try? identity.map(store.lockedAccount)
            var all = load()
            all[key] = Cached(account: account, at: now)
            try? store.write(ObservationStore.encoder(pretty: true).encode(all), to: url)
            return account
        }
    }
}
