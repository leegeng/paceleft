import PaceLeftKit
import CollectorCore
import Foundation

let version = "0.1.1"
let usage = """
paceleft-collector \(version) — reads AI subscription usage through each CLI's official interface.

Commands:
  codex [--watch] [--codex PATH]   Read Codex rate limits from the Codex App Server.
                                   --watch keeps reading when Codex reports an update.
  claude [--claude PATH]           Read Claude Code's limits with its `/usage` command (no model request).
  claude-statusline                Status line command for Claude Code (reads stdin).
  claude-install [--yes]           Set PaceLeft as Claude Code's status line. Keeps your current
                                   status line running and saves it for uninstall. Dry run without --yes.
  claude-uninstall [--yes]         Restore the previous status line.
  grok [--grok PATH]               Read Grok's weekly limit with `grok usage --json`.
  show                             Print the latest stored observations.

Stores quota percentages and reset times only, in:
  \(ObservationStore.defaultDirectory().path)
"""

// Line-buffered even when piped to a file or another program, so `codex --watch` output
// shows up as each update arrives instead of when the buffer fills.
setvbuf(stdout, nil, _IOLBF, 0)

let allArgs = Array(CommandLine.arguments.dropFirst())
let command = allArgs.first ?? "help"
let args = Array(allArgs.dropFirst())
@MainActor func flag(_ name: String) -> Bool { args.contains(name) }
@MainActor func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let store = ObservationStore(directory: ObservationStore.defaultDirectory())

func describe(_ snapshot: UsageSnapshot) -> String {
    let time = DateFormatter()
    time.dateStyle = .short
    time.timeStyle = .short
    var lines = ["\(snapshot.provider.product)\(snapshot.plan.map { " (\($0))" } ?? "")\(store.account(of: snapshot)?.label.map { " · \($0)" } ?? "") — observed \(time.string(from: snapshot.fetchedAt))"]
    for w in snapshot.windows.sorted(by: { ($0.isPrimary ? 0 : 1, $0.durationSeconds ?? .max) < ($1.isPrimary ? 0 : 1, $1.durationSeconds ?? .max) }) {
        let used = w.usedPercent.map { String(format: "%.0f%% used", $0) } ?? "—"
        let reset = w.resetsAt.map { "resets \(time.string(from: $0))" } ?? "reset unknown"
        let scope = w.scope == "all" ? "" : " · \(w.scope)"
        lines.append("  \(w.label)\(scope): \(used), \(reset)")
    }
    return lines.joined(separator: "\n")
}

switch command {
case "codex":
    guard let path = option("--codex") ?? CodexProcessChannel.locateCodex() else {
        fail(CodexAppServerError.codexNotFound.safeMessage)
    }
    do {
        let client = CodexAppServerClient(channel: try CodexProcessChannel(codexPath: path))
        try await client.initialize(clientVersion: version)
        print(describe(try await CodexCollector.collectOnce(client: client, store: store)))
        if flag("--watch") {
            print("Watching for Codex usage updates. Press Ctrl-C to stop.")
            while try await client.waitForUpdate() {
                print(describe(try await CodexCollector.collectOnce(client: client, store: store)))
            }
        }
        await client.close()
    } catch let error as CodexAppServerError {
        fail(error.safeMessage)
    } catch let error as NormalizationError {
        switch error {
        case .malformed: fail("Couldn't read Codex usage from the App Server response.")
        case .noSupportedWindows: fail("Codex reported no usage windows for this account.")
        }
    } catch {
        fail("Couldn't read Codex usage.")
    }

case "claude":
    guard let path = option("--claude") ?? ClaudeCLIAccount.locate() else { fail("Claude Code CLI not found.") }
    do {
        print(describe(try await ClaudeCLIUsage.collectOnce(claudePath: path, store: store)))
    } catch let error as ClaudeCLIUsage.Failure {
        switch error {
        case .notFound: fail("Claude Code CLI not found.")
        case .timedOut: fail("Claude Code's /usage didn't finish in 30 seconds.")
        case .unsupportedVersion: fail("This Claude Code version is too old for this. Run `claude update`.")
        case .usedModel: fail("This Claude Code version sent /usage to a model, so PaceLeft won't run it until Claude Code is updated.")
        case .exited(let code): fail("Claude Code's /usage exited with status \(code). Check that you're signed in (`claude auth login`).")
        case .noLimits: fail("Claude Code didn't report plan limits. Check that you're signed in with a Claude subscription.")
        }
    } catch {
        fail("Couldn't store Claude usage.")
    }

case "claude-statusline":
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let hasLimits = (try? CompanionNormalizer.claudeStatusLine(input)) != nil
    let account = hasLimits ? await ClaudeCLIAccount.current(store: store) : nil
    let snapshot = ClaudeStatusLine.capture(input, store: store, account: account) ?? (try? store.latest(.claude)) ?? nil
    let files = ClaudeStatusLineFiles(settings: ClaudeStatusLineFiles.defaultSettings(), collectorDirectory: store.directory)
    if let previous = ClaudeSettingsEditor.previousCommand(try? Data(contentsOf: files.previous)) {
        FileHandle.standardOutput.write(ClaudeStatusLine.runPrevious(command: previous, input: input))
    } else {
        print(ClaudeStatusLine.defaultLine(snapshot))
    }

case "claude-install", "claude-uninstall":
    let settingsPath = option("--settings").map { URL(fileURLWithPath: $0) } ?? ClaudeStatusLineFiles.defaultSettings()
    let installer = ClaudeStatusLineInstaller(store: store, settings: settingsPath)
    do {
        if command == "claude-install" {
            let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
            if case .installed(let installed, _) = installer.state(), installed == executable {
                print("PaceLeft is already Claude Code's status line."); break
            }
            let preview = try installer.previewInstall(executable: executable)
            print("Settings: \(preview.settingsPath)")
            print(preview.hadPrevious ? "Your current status line will keep running; PaceLeft passes its output through."
                                      : "No status line is set now; PaceLeft will show a short usage line.")
            if executable.contains("/.build/") {
                print("Note: this binary is inside a build folder. Move it somewhere stable before installing for daily use.")
            }
            guard flag("--yes") else { print("Dry run. Run again with --yes to apply."); break }
            if let backup = try installer.install(executable: executable, label: command) {
                print("Backed up settings to \(backup.path)")
            }
            print("Installed. Claude Code reads usage into PaceLeft from the next status line update.")
        } else {
            let preview = try installer.previewUninstall()
            print("Settings: \(preview.settingsPath)")
            guard flag("--yes") else { print("Dry run. Run again with --yes to restore your previous status line."); break }
            if let backup = try installer.uninstall(label: command) {
                print("Backed up settings to \(backup.path)")
            }
            print("Restored the previous status line. Stored usage history is kept.")
        }
    } catch ClaudeSettingsEditor.EditError.settingsNotAnObject {
        fail("Claude Code settings aren't a JSON object. Nothing was changed.")
    } catch ClaudeSettingsEditor.EditError.notInstalled {
        fail("PaceLeft isn't set as the status line. Nothing was changed.")
    } catch ClaudeSettingsEditor.EditError.modifiedSinceInstall {
        fail("The status line was changed after PaceLeft was installed. Nothing was changed.")
    } catch {
        fail("Couldn't update Claude Code settings. Nothing was changed.")
    }

case "grok":
    guard let path = option("--grok") ?? GrokCLIUsage.locate() else { fail("Grok CLI not found.") }
    do {
        print(describe(try await GrokCLIUsage.collectOnce(grokPath: path, store: store)))
    } catch let error as GrokCLIUsage.Failure {
        switch error {
        case .notFound: fail("Grok CLI not found.")
        case .timedOut: fail("grok usage didn't finish in 30 seconds.")
        case .exited(let code): fail("grok usage exited with status \(code). Check that Grok is up to date and signed in (`grok login`).")
        case .noLimits: fail("grok usage didn't report a weekly limit.")
        }
    } catch {
        fail("Couldn't store Grok usage.")
    }

case "show":
    let latest = (try? store.loadLatest()) ?? [:]
    if latest.isEmpty { print("No observations yet.") }
    for provider in Provider.allCases {
        for snapshot in latest.values.filter({ $0.provider == provider }).sorted(by: { $0.fetchedAt > $1.fetchedAt }) {
            print(describe(snapshot))
        }
    }

case "help", "--help", "-h":
    print(usage)

default:
    fail("Unknown command: \(command)\n\n\(usage)", code: 64)
}
