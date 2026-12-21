import PaceLeftKit
@testable import CollectorCore
import Foundation
import Testing

private func tempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("paceleft-collector-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let statusLineInput = Data("""
{"session_id":"s-1","transcript_path":"/tmp/x/transcript.jsonl","cwd":"/tmp/x",
 "model":{"id":"m","display_name":"M"},"cost":{"total_cost_usd":1.5},
 "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1797094800},
                "seven_day":{"used_percentage":41,"resets_at":1797359760}}}
""".utf8)

/// Scripted App Server: answers requests from a table and records what the client sent.
private actor FakeChannel: JSONLineChannel {
    var sent: [[String: Any]] = []
    var queued: [Data] = []
    let responder: @Sendable ([String: Any]) -> [Data]

    init(responder: @escaping @Sendable ([String: Any]) -> [Data]) { self.responder = responder }

    func send(_ line: Data) async throws {
        let object = try JSONSerialization.jsonObject(with: line) as! [String: Any]
        sent.append(object)
        queued.append(contentsOf: responder(object))
    }

    func nextLine() async throws -> Data? { queued.isEmpty ? nil : queued.removeFirst() }
    func close() async {}
    func push(_ line: String) { queued.append(Data(line.utf8)) }
    func methods() -> [String] { sent.compactMap { $0["method"] as? String } }
}

private func line(_ s: String) -> Data { Data(s.utf8) }

private let rateLimitsResult = """
{"rateLimits":{"limitId":"codex","planType":"pro","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1797094800},
"secondary":{"usedPercent":34,"windowDurationMins":10080,"resetsAt":1797359760}},"accountId":"acct-should-not-be-stored"}
"""

@Suite("Observation store")
struct ObservationStoreTests {
    @Test func recordsLatestAndAppendsHistoryOnChangeOnly() throws {
        let store = ObservationStore(directory: tempDirectory())
        let t0 = Date(timeIntervalSince1970: 1_797_000_000)
        let first = try #require(ClaudeStatusLine.capture(statusLineInput, store: store, now: t0))
        #expect(first.provider == .claude && first.source == .external && first.accountId == "local")

        // Same values a minute later: latest updates, history doesn't grow.
        _ = ClaudeStatusLine.capture(statusLineInput, store: store, now: t0.addingTimeInterval(60))
        #expect(try store.history().count == 1)
        #expect(try store.latest(.claude)?.fetchedAt == t0.addingTimeInterval(60))

        // Same values after the history interval: one more line.
        _ = ClaudeStatusLine.capture(statusLineInput, store: store, now: t0.addingTimeInterval(400))
        #expect(try store.history().count == 2)

        // Changed values: appended right away.
        let changed = Data(String(decoding: statusLineInput, as: UTF8.self).replacingOccurrences(of: "23.5", with: "30").utf8)
        _ = ClaudeStatusLine.capture(changed, store: store, now: t0.addingTimeInterval(410))
        #expect(try store.history().count == 3)
        #expect(try store.latest(.claude)?.primary(.shortTerm)?.usedPercent == 30)
    }

    @Test func storesOnlyQuotaFields() throws {
        let store = ObservationStore(directory: tempDirectory())
        _ = ClaudeStatusLine.capture(statusLineInput, store: store)
        let latest = try String(contentsOf: store.latestURL, encoding: .utf8)
        let history = try String(contentsOf: store.historyURL, encoding: .utf8)
        for text in [latest, history] {
            for forbidden in ["transcript", "/tmp/x", "s-1", "total_cost", "display_name"] {
                #expect(!text.contains(forbidden), "stored data contains \(forbidden)")
            }
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: store.latestURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func missingRateLimitsKeepsLastObservation() throws {
        let store = ObservationStore(directory: tempDirectory())
        _ = ClaudeStatusLine.capture(statusLineInput, store: store)
        #expect(ClaudeStatusLine.capture(Data(#"{"session_id":"s"}"#.utf8), store: store) == nil)
        #expect(ClaudeStatusLine.capture(Data("not json".utf8), store: store) == nil)
        #expect(try store.latest(.claude)?.primary(.weekly)?.usedPercent == 41)
    }

    @Test func defaultLineShowsUsedPercentages() {
        let usage = try! CompanionNormalizer.claudeStatusLine(statusLineInput)
        let snapshot = ObservationStore.snapshot(.claude, usage, at: Date())
        #expect(ClaudeStatusLine.defaultLine(snapshot) == "PaceLeft · 5h 24% used · wk 41% used")
        #expect(ClaudeStatusLine.defaultLine(nil) == "PaceLeft")
    }
}

@Suite("Codex App Server client")
struct CodexAppServerClientTests {
    private func responder(_ request: [String: Any]) -> [Data] {
        guard let id = request["id"] as? Int, let method = request["method"] as? String else { return [] }
        switch method {
        case "initialize":
            return [line(#"{"id":\#(id),"result":{"userAgent":"codex","codexHome":"/tmp/c","platformFamily":"unix","platformOs":"macos"}}"#)]
        case "account/rateLimits/read":
            // A notification and a server request arrive before the response; both are skipped.
            return [line(#"{"method":"account/rateLimits/updated","params":{"rateLimits":{}}}"#),
                    line(#"{"id":99,"method":"item/tool/requestUserInput","params":{}}"#),
                    line(#"{"id":\#(id),"result":\#(rateLimitsResult.replacingOccurrences(of: "\n", with: ""))}"#)]
        default:
            return [line(#"{"id":\#(id),"error":{"code":-32601,"message":"no"}}"#)]
        }
    }

    @Test func handshakeThenReadStoresNormalizedSnapshot() async throws {
        let channel = FakeChannel(responder: responder)
        let client = CodexAppServerClient(channel: channel)
        try await client.initialize(clientVersion: "test")
        let store = ObservationStore(directory: tempDirectory())
        let snapshot = try await CodexCollector.collectOnce(client: client, store: store)
        #expect(snapshot.plan == "Pro")
        #expect(snapshot.primary(.shortTerm)?.usedPercent == 12)
        #expect(snapshot.primary(.weekly)?.usedPercent == 34)
        #expect(await channel.methods() == ["initialize", "initialized", "account/rateLimits/read", "account/read"])
        // The update seen while waiting is delivered to the watcher.
        #expect(try await client.waitForUpdate())
        // The provider's account id is not stored.
        let stored = try String(contentsOf: store.latestURL, encoding: .utf8)
        #expect(!stored.contains("acct-should-not-be-stored"))
    }

    @Test func rpcErrorKeepsOnlyTheCode() async throws {
        let channel = FakeChannel { request in
            guard let id = request["id"] as? Int else { return [] }
            return [line(#"{"id":\#(id),"error":{"code":-32001,"message":"secret-looking detail"}}"#)]
        }
        let client = CodexAppServerClient(channel: channel)
        await #expect(throws: CodexAppServerError.rpcError(code: -32001)) { try await client.initialize(clientVersion: "t") }
        #expect(!CodexAppServerError.rpcError(code: -32001).safeMessage.contains("secret"))
    }

    @Test func closedStreamFails() async throws {
        let client = CodexAppServerClient(channel: FakeChannel { _ in [] })
        await #expect(throws: CodexAppServerError.closed) { try await client.initialize(clientVersion: "t") }
    }

    @Test func onlyReadMethodsAreAllowed() {
        #expect(CodexAppServerClient.readMethods == ["initialize", "account/rateLimits/read", "account/read"])
    }
}

@Suite("Claude settings editor")
struct ClaudeSettingsEditorTests {
    let exe = "/Applications/PaceLeft.app/Contents/MacOS/paceleft-collector"

    private func object(_ data: Data) -> [String: Any] { try! JSONSerialization.jsonObject(with: data) as! [String: Any] }

    @Test func installKeepsOtherKeysAndChainsPrevious() throws {
        let settings = Data(#"{"model":"opus","statusLine":{"type":"command","command":"~/bin/my-line.sh","padding":1},"permissions":{"allow":["Bash(ls)"]}}"#.utf8)
        let plan = try ClaudeSettingsEditor.planInstall(settings: settings, executable: exe)
        #expect(plan.hadPrevious && !plan.alreadyInstalled)
        let new = object(plan.settings)
        #expect(new["model"] as? String == "opus")
        #expect((new["permissions"] as? [String: Any])?["allow"] as? [String] == ["Bash(ls)"])
        let line = try #require(new["statusLine"] as? [String: Any])
        #expect(line["command"] as? String == "'\(exe)' claude-statusline")
        #expect(line["padding"] as? Int == 1)
        #expect(ClaudeSettingsEditor.previousCommand(plan.previous) == "~/bin/my-line.sh")

        // Installing again is a no-op.
        #expect(try ClaudeSettingsEditor.planInstall(settings: plan.settings, executable: exe).alreadyInstalled)

        // Uninstall puts the previous value back.
        let restored = object(try ClaudeSettingsEditor.planUninstall(settings: plan.settings, previous: plan.previous))
        let back = try #require(restored["statusLine"] as? [String: Any])
        #expect(back["command"] as? String == "~/bin/my-line.sh" && back["padding"] as? Int == 1)
        #expect(restored["model"] as? String == "opus")
    }

    @Test func installWithoutPreviousThenUninstallRemovesKey() throws {
        let plan = try ClaudeSettingsEditor.planInstall(settings: nil, executable: exe)
        #expect(!plan.hadPrevious)
        #expect(ClaudeSettingsEditor.previousCommand(plan.previous) == nil)
        let restored = object(try ClaudeSettingsEditor.planUninstall(settings: plan.settings, previous: plan.previous))
        #expect(restored["statusLine"] == nil)
    }

    @Test func uninstallRefusesWhenUserChangedIt() throws {
        let changed = Data(#"{"statusLine":{"type":"command","command":"other"}}"#.utf8)
        #expect(throws: ClaudeSettingsEditor.EditError.modifiedSinceInstall) {
            try ClaudeSettingsEditor.planUninstall(settings: changed, previous: nil)
        }
        #expect(throws: ClaudeSettingsEditor.EditError.notInstalled) {
            try ClaudeSettingsEditor.planUninstall(settings: Data("{}".utf8), previous: nil)
        }
        #expect(throws: ClaudeSettingsEditor.EditError.settingsNotAnObject) {
            try ClaudeSettingsEditor.planInstall(settings: Data("[]".utf8), executable: exe)
        }
    }

    @Test func quotesPathsWithSpacesAndQuotes() {
        #expect(ClaudeSettingsEditor.command(executable: "/a b/it's/paceleft-collector")
            == #"'/a b/it'\''s/paceleft-collector' claude-statusline"#)
    }

    @Test func chainedCommandGetsSameStdin() {
        let out = ClaudeStatusLine.runPrevious(command: "cat | wc -c | tr -d ' '", input: Data("hello".utf8))
        #expect(String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "5")
        let slow = ClaudeStatusLine.runPrevious(command: "sleep 5; echo late", input: Data(), timeout: 0.3)
        #expect(slow.isEmpty)
    }
}

@Suite("Claude status line installer")
struct ClaudeStatusLineInstallerTests {
    private let appExe = "/Applications/PaceLeft.app/Contents/MacOS/paceleft-collector"
    private let cliExe = "/usr/local/bin/paceleft-collector"

    private func make() throws -> (ClaudeStatusLineInstaller, URL) {
        let dir = tempDirectory()
        let settings = dir.appendingPathComponent("claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"model":"opus","statusLine":{"type":"command","command":"~/bin/line.sh"}}"#.utf8).write(to: settings)
        let installer = ClaudeStatusLineInstaller(files: ClaudeStatusLineFiles(settings: settings, collectorDirectory: dir),
                                                  collectorDirectory: dir)
        return (installer, dir)
    }

    @Test func roundTripWithPreviewsAndBackups() throws {
        let (installer, dir) = try make()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(installer.state() == .notInstalled(hasOtherStatusLine: true))

        let preview = try installer.previewInstall(executable: cliExe)
        #expect(preview.before.contains("~/bin/line.sh") && preview.after.contains("claude-statusline"))
        #expect(preview.hadPrevious)

        let backup = try #require(try installer.install(executable: cliExe))
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(installer.state() == .installed(executable: cliExe, chains: true))

        // Already ours at another path: only the command moves; the saved previous line stays.
        let retarget = try installer.previewInstall(executable: appExe)
        #expect(retarget.before.contains(cliExe) && retarget.after.contains(appExe))
        try installer.install(executable: appExe)
        #expect(installer.state() == .installed(executable: appExe, chains: true))
        #expect(try installer.install(executable: appExe) == nil)

        let restore = try installer.previewUninstall()
        #expect(restore.after.contains("~/bin/line.sh"))
        try installer.uninstall()
        let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: installer.files.settings)) as? [String: Any]
        #expect((restored?["statusLine"] as? [String: Any])?["command"] as? String == "~/bin/line.sh")
        #expect(restored?["model"] as? String == "opus")
        #expect(installer.state() == .notInstalled(hasOtherStatusLine: true))
        let backups = try FileManager.default.contentsOfDirectory(atPath: installer.files.backupDirectory.path)
        #expect(backups.count == 3)
    }

    @Test func noticesWhenAnotherToolReplacesTheStatusLine() throws {
        let (installer, dir) = try make()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!installer.wasReplaced())
        try installer.install(executable: cliExe)
        #expect(!installer.wasReplaced())

        // Another tool writes its own status line over ours.
        let other = Data(#"{"model":"opus","statusLine":{"type":"command","command":"orca statusline"}}"#.utf8)
        try other.write(to: installer.files.settings)
        #expect(installer.wasReplaced())

        // Installing again chains the new tool's line; the line saved first goes to the backups.
        try installer.install(executable: cliExe)
        #expect(!installer.wasReplaced())
        #expect(installer.state() == .installed(executable: cliExe, chains: true))
        #expect(ClaudeSettingsEditor.previousCommand(try Data(contentsOf: installer.files.previous)) == "orca statusline")
        let saved = try FileManager.default.contentsOfDirectory(atPath: installer.files.backupDirectory.path)
            .filter { $0.hasPrefix("claude-statusline-") }
        #expect(saved.count == 1)
        let first = try Data(contentsOf: installer.files.backupDirectory.appendingPathComponent(saved[0]))
        #expect(ClaudeSettingsEditor.previousCommand(first) == "~/bin/line.sh")

        // Or keep the other tool's line and stop the notice.
        try other.write(to: installer.files.settings)
        try installer.forgetReplaced()
        #expect(!installer.wasReplaced())
        #expect(try Data(contentsOf: installer.files.settings) == other)

        // A normal uninstall never counts as replaced.
        try installer.install(executable: cliExe)
        try installer.uninstall()
        #expect(!installer.wasReplaced())
    }

    @Test func readsExecutableBackFromCommand() {
        let path = "/a b/it's/paceleft-collector"
        #expect(ClaudeSettingsEditor.executable(fromCommand: ClaudeSettingsEditor.command(executable: path)) == path)
        #expect(ClaudeSettingsEditor.executable(fromCommand: "paceleft-collector claude-statusline") == nil)
    }
}

@Suite("Latest values per account")
struct LatestPerAccountTests {
    @Test func newestObservationStaysLatestAndRemembersItsOrigin() throws {
        let store = ObservationStore(directory: tempDirectory())
        let t0 = Date(timeIntervalSince1970: 1_797_000_000)
        _ = ClaudeStatusLine.capture(statusLineInput, store: store, now: t0)
        #expect(store.origin(.claude) == .statusLine)

        let usage = try CompanionNormalizer.claudeStatusLine(statusLineInput)
        try store.record(ObservationStore.snapshot(.claude, usage, at: t0.addingTimeInterval(300)), origin: .cliUsage)
        #expect(store.origin(.claude) == .cliUsage)

        // An older observation arriving late goes to history only.
        try store.record(ObservationStore.snapshot(.claude, usage, at: t0.addingTimeInterval(60)), origin: .statusLine)
        #expect(try store.latest(.claude)?.fetchedAt == t0.addingTimeInterval(300))
        #expect(store.origin(.claude) == .cliUsage)
    }

    @Test func accountsNeverMixAndUnknownValuesGiveWay() async throws {
        let store = ObservationStore(directory: tempDirectory())
        let t0 = Date(timeIntervalSince1970: 1_797_000_000)
        let usage = try CompanionNormalizer.claudeStatusLine(statusLineInput)
        _ = ClaudeStatusLine.capture(statusLineInput, store: store, now: t0)
        #expect(try store.loadLatest().keys.sorted() == ["claude"])

        let work = MacAccount(id: "aa", label: "wo***@x.example"), home = MacAccount(id: "bb", label: nil)
        _ = ClaudeStatusLine.capture(statusLineInput, store: store, account: work, now: t0.addingTimeInterval(10))
        try store.record(ObservationStore.snapshot(.claude, usage, at: t0.addingTimeInterval(20), account: home), origin: .cliUsage)
        #expect(try store.loadLatest().keys.sorted() == ["claude.aa", "claude.bb"])
        #expect(store.origin(slot: "claude.aa") == .statusLine && store.origin(slot: "claude.bb") == .cliUsage)

        try store.forget(slot: "claude.aa")
        #expect(try store.loadLatest().keys.sorted() == ["claude.bb"])
        #expect(try store.history().count == 3)
    }

    @Test func claudeCLIAccountIsReusedForAMinutePerConfigFolder() async throws {
        let dir = tempDirectory(), store = ObservationStore(directory: tempDirectory())
        let script = dir.appendingPathComponent("claude")
        func signIn(_ email: String) throws {
            try Data("#!/bin/sh\necho '{\"loggedIn\":true,\"email\":\"\(email)\",\"orgId\":\"o\"}'\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        let t0 = Date(timeIntervalSince1970: 1_797_000_000)
        func current(_ after: TimeInterval, _ env: [String: String] = [:]) async -> String? {
            await ClaudeCLIAccount.current(claudePath: script.path, store: store, environment: env, now: t0.addingTimeInterval(after))?.label
        }
        try signIn("first@x.example")
        #expect(await current(0) == "fi***@x.example")
        try signIn("other@x.example")
        #expect(await current(30) == "fi***@x.example")
        #expect(await current(30, ["CLAUDE_CONFIG_DIR": "/work"]) == "ot***@x.example")
        #expect(await current(61) == "ot***@x.example")
    }
}

@Suite("Grok CLI usage")
struct GrokCLIUsageTests {
    static let ok = #"{"status":"ok","plan":"Super","period":"weekly","usedPercent":34.5,"resetsAt":"2026-12-22T03:26:56Z","payAsYouGo":{"mode":"unlimited","usedCents":7},"partialFailure":null}"#

    @Test func readsOnlyTheWeeklyLimit() throws {
        let usage = try CompanionNormalizer.grokUsage(Data(Self.ok.utf8))
        let w = try #require(usage.windows.first)
        #expect(usage.windows.count == 1 && usage.plan == "Super")
        #expect(w.id == "grok.weekly.all" && w.kind == .weekly && w.isPrimary) // same id as the direct connection
        #expect(w.usedPercent == 34.5 && w.resetsAt == ISO8601DateFormatter().date(from: "2026-12-22T03:26:56Z"))
    }

    @Test(arguments: [
        #"{"status":"error","period":"weekly","usedPercent":3}"#,
        #"{"status":"ok","period":"monthly","usedPercent":3}"#,
        #"{"status":"ok","period":"weekly","usedPercent":null}"#,
        #"{"status":"ok","period":"weekly","usedPercent":140}"#,
        #"{"usedPercent":3}"#, "Usage limits are managed by your team.",
    ])
    func refusesWhatIsNotAWeeklyLimit(_ text: String) {
        #expect(throws: NormalizationError.self) { try CompanionNormalizer.grokUsage(Data(text.utf8)) }
    }

    /// A stand-in `grok` script, to run the real process path.
    func fake(_ body: String) throws -> (path: String, store: ObservationStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("grok")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script.path, ObservationStore(directory: dir.appendingPathComponent("store")))
    }

    @Test func storesAReadingAndKeepsItWhenALaterReadFails() async throws {
        let (path, store) = try fake(#"[ "$*" = "usage --json" ] && { echo '\#(Self.ok)'; exit; }; echo '{"isAuthenticated":true,"userInfo":{"userId":4242,"email":"someone@work.example"}}'"#)
        try await GrokCLIUsage.collectOnce(grokPath: path, store: store)
        #expect(try store.latest(.grok)?.windows.first?.usedPercent == 34.5)
        #expect(store.origin(.grok) == .cliUsage)
        #expect(try store.latest(.grok).flatMap(store.account(of:))?.label == "so***@work.example")
        for file in try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil) {
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            #expect(!text.contains("someone@") && !text.contains("4242"), "\(file.lastPathComponent) holds the account")
        }
        #expect(!(try String(contentsOf: store.latestURL, encoding: .utf8)).contains("usedCents"))

        let signedOut = try fake("echo 'not signed in' >&2; exit 1").path
        await #expect(throws: GrokCLIUsage.Failure.exited(1)) { try await GrokCLIUsage.collectOnce(grokPath: signedOut, store: store) }
        let slow = try fake("exec sleep 20").path
        await #expect(throws: GrokCLIUsage.Failure.timedOut) {
            try await GrokCLIUsage.collectOnce(grokPath: slow, store: store, timeout: 0.5)
        }
        await #expect(throws: GrokCLIUsage.Failure.notFound) {
            try await GrokCLIUsage.collectOnce(grokPath: slow + "-missing", store: store)
        }
        // Ignores the signal and keeps the output open: the read still ends at its deadline.
        let stuck = try fake("trap '' TERM; sleep 8").path
        let started = ContinuousClock.now
        await #expect(throws: GrokCLIUsage.Failure.timedOut) {
            try await GrokCLIUsage.collectOnce(grokPath: stuck, store: store, timeout: 0.5)
        }
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(try store.latest(.grok)?.windows.first?.usedPercent == 34.5)
    }
}

@Suite("Claude Code /usage")
struct ClaudeCLIUsageTests {
    static let report = #"{"type":"assistant","usage_report":{"rate_limits":{"limits":[{"kind":"session","percent":3,"resets_at":"2026-12-21T08:30:00+00:00"},{"kind":"weekly_all","percent":12,"resets_at":"2026-12-24T23:00:00+00:00"}]}}}"#
    static let free = #"{"type":"result","num_turns":0,"total_cost_usd":0}"#

    /// A stand-in `claude` that logs each `/usage` run next to itself.
    func fake(version: String = "2.1.353", _ usage: String) throws -> (path: String, runs: () -> Int, store: ObservationStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("claude"), log = dir.appendingPathComponent("runs")
        try Data("""
        #!/bin/sh
        case "$1" in
        --version) echo '\(version) (Claude Code)';;
        auth) echo '{"loggedIn":true,"email":"someone@work.example","orgId":"org-1"}';;
        -p) echo run >> '\(log.path)'; \(usage);;
        esac

        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let runs = { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").count }
        return (script.path, runs, ObservationStore(directory: dir.appendingPathComponent("store")))
    }

    @Test func storesAReadingUnderTheSignedInAccount() async throws {
        let (path, _, store) = try fake("echo '\(Self.report)'; echo '\(Self.free)'")
        let snapshot = try await ClaudeCLIUsage.collectOnce(claudePath: path, store: store)
        #expect(snapshot.primary(.shortTerm)?.usedPercent == 3 && snapshot.primary(.weekly)?.usedPercent == 12)
        #expect(store.origin(.claude) == .cliUsage)
        #expect(store.account(of: snapshot)?.label == "so***@work.example")
    }

    @Test func aVersionThatUsesAModelIsNotRunAgain() async throws {
        let (path, runs, store) = try fake("echo '\(Self.report)'; echo '{\"type\":\"result\",\"num_turns\":1,\"total_cost_usd\":0.01}'")
        for _ in 0..<2 {
            await #expect(throws: ClaudeCLIUsage.Failure.usedModel) { try await ClaudeCLIUsage.collectOnce(claudePath: path, store: store) }
        }
        #expect(runs() == 1)
        #expect(try store.latest(.claude) == nil)
        // An updated CLI gets another try.
        let updated = try fake(version: "2.1.354", "echo '\(Self.report)'; echo '\(Self.free)'")
        try await ClaudeCLIUsage.collectOnce(claudePath: updated.path, store: store)
        #expect(try store.latest(.claude) != nil)
    }

    @Test func anOldVersionIsNeverAskedForUsage() async throws {
        let (path, runs, store) = try fake(version: "2.1.352", "echo '\(Self.report)'")
        await #expect(throws: ClaudeCLIUsage.Failure.unsupportedVersion) { try await ClaudeCLIUsage.collectOnce(claudePath: path, store: store) }
        #expect(runs() == 0)
    }

    @Test(arguments: [("2.1.353 (Claude Code)", true), ("2.2.0", true), ("3.0.0", true), ("2.1.99", false),
                      ("1.9.999", false), ("", false), ("2.1", false), ("2.1.x", false)])
    func versions(_ text: String, _ supported: Bool) {
        #expect(ClaudeCLIUsage.isSupported(text) == supported)
    }

    @Test func aFailedReadStoresNothing() async throws {
        let noLimits = try fake("echo '\(Self.free)'")
        await #expect(throws: ClaudeCLIUsage.Failure.noLimits) { try await ClaudeCLIUsage.collectOnce(claudePath: noLimits.path, store: noLimits.store) }
        let failed = try fake("exit 1")
        await #expect(throws: ClaudeCLIUsage.Failure.exited(1)) { try await ClaudeCLIUsage.collectOnce(claudePath: failed.path, store: failed.store) }
        #expect(try noLimits.store.latest(.claude) == nil && failed.store.latest(.claude) == nil)
    }
}
