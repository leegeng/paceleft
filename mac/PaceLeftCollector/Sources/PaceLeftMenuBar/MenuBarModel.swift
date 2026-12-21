import PaceLeftKit
import CollectorCore
import Foundation
import Observation
import ServiceManagement

/// English or Korean, following the app's resolved localization like the iOS app does.
nonisolated func T(_ en: String, _ ko: String) -> String { AppLanguage.current == .ko ? ko : en }

/// Korean or English text for a Codex App Server error. Holds no payload, only the kind and code.
nonisolated func codexMessage(_ error: CodexAppServerError) -> String {
    switch error {
    case .codexNotFound: T("Codex CLI not found.", "Codex CLI를 찾지 못했습니다.")
    case .launchFailed: T("Couldn't start the Codex App Server.", "Codex App Server를 시작하지 못했습니다.")
    case .closed: T("The Codex App Server closed the connection.", "Codex App Server가 연결을 닫았습니다.")
    case .timeout: T("The Codex App Server didn't answer in time.", "Codex App Server가 제때 응답하지 않았습니다.")
    case .rpcError(let code):
        T("The Codex App Server returned an error (code \(code)). If you're signed out, run `codex login` in Terminal.",
          "Codex App Server가 오류를 돌려줬습니다(코드 \(code)). 로그아웃 상태라면 터미널에서 `codex login`을 실행하세요.")
    case .malformedResponse: T("Couldn't read the Codex App Server's response.", "Codex App Server 응답을 읽지 못했습니다.")
    }
}

/// Menu bar state. Reads the collector's local store; reads Codex through its App Server, Claude
/// Code through `/usage` and Grok through `grok usage` on a timer (those reads cost no usage); also
/// shows Claude values the status line wrote. Its only network use is the user's iCloud, when sending is on. No credentials.
@MainActor
@Observable
final class MenuBarModel {
    enum CodexState: Equatable {
        case idle
        case reading
        case failed(String)
        case notFound
    }

    /// Codex App Server read interval. Reading is free; this only bounds how stale the menu gets.
    static let codexInterval: Duration = .seconds(300)

    /// `claude -p "/usage"` read interval. Between reads, the status line brings newer values.
    static let claudeInterval: Duration = .seconds(300)

    /// Longer than Codex: each `grok usage` leaves a small log file in `~/.grok` that Grok doesn't
    /// clean up soon, and a weekly limit moves slowly. Under 15 minutes, after which the iPhone
    /// calls a value stale.
    static let grokInterval: Duration = .seconds(600)

    let store = ObservationStore(directory: ObservationStore.defaultDirectory())
    let installer: ClaudeStatusLineInstaller
    /// The collector bundled next to this app, used as the status line command. nil when the app
    /// isn't running from its bundle (e.g. `swift run`).
    let bundledCollector: String?

    /// One account of one provider, as last observed on this Mac.
    struct Item: Identifiable, Equatable {
        /// `ObservationStore.slot`.
        var id: String
        var snapshot: UsageSnapshot
        var account: MacAccount?
        var origin: ObservationOrigin?
        var provider: Provider { snapshot.provider }
    }

    /// Every account seen, newest first within a provider's fixed order.
    private(set) var items: [Item] = []
    private(set) var codex: CodexState = .idle
    /// `grok usage --json`, read on a timer (no model request).
    private(set) var grok: CheckState = .idle
    /// `claude -p "/usage"`, read on a timer (no model request).
    private(set) var claude: CheckState = .idle
    private(set) var statusLine: ClaudeStatusLineInstaller.State = .notInstalled(hasOtherStatusLine: false)
    /// Installed earlier but no longer PaceLeft's (another tool took the status line over).
    private(set) var statusLineReplaced = false
    private(set) var launchAtLogin = false
    var now = Date()

    private var timers: [Task<Void, Never>] = []

    enum CheckState: Equatable {
        case idle
        case running
        case notFound
        case failed(String)
    }

    // MARK: Send to iPhone

    enum SyncState: Equatable {
        /// This build has no iCloud container (e.g. the ad hoc `build-app.sh` bundle).
        case notConfigured
        case idle
        case sending
        case failed(String)
    }

    /// The user's iCloud private database. nil when the build has no iCloud container.
    let cloud = CompanionCloudStore.fromBundle()
    private(set) var sync: SyncState = .idle
    /// Accounts (`Item.id`) whose values go to the iPhone. Chosen one by one; new ones start off.
    private(set) var sendItems = Set(UserDefaults.standard.stringArray(forKey: sendItemsKey) ?? []) {
        didSet { UserDefaults.standard.set(sendItems.sorted(), forKey: Self.sendItemsKey) }
    }
    /// Turned off, but the value is still in iCloud (e.g. offline). Kept until it is deleted.
    private var removals = Set(UserDefaults.standard.stringArray(forKey: removalsKey) ?? []) {
        didSet { UserDefaults.standard.set(removals.sorted(), forKey: Self.removalsKey) }
    }
    /// When each account's latest observation was last written to iCloud.
    private(set) var lastSent: [String: Date] = [:]
    private var sentIds: [String: UUID] = [:]
    private var retryAfter = Date.distantPast
    private static let sendItemsKey = "sendItems"
    private static let removalsKey = "sendItemRemovals"
    private static let deviceIdKey = "macDeviceId"

    /// This Mac as the iPhone sees it: a random id made here once, and the Mac's name from
    /// System Settings → General → Sharing (read each time, so renaming the Mac carries over).
    static var macSource: MacSource {
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: deviceIdKey).flatMap(UUID.init(uuidString:)) ?? {
            let new = UUID()
            defaults.set(new.uuidString, forKey: deviceIdKey)
            return new
        }()
        let raw = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return MacSource(deviceId: id, deviceName: String((raw.isEmpty ? "Mac" : raw).prefix(MacSource.maxNameLength)))
    }

    init() {
        installer = ClaudeStatusLineInstaller(store: store)
        // Only inside PaceLeft.app: a `swift run` build would otherwise point Claude Code at a
        // collector in the build folder, which goes away on the next clean.
        bundledCollector = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.url(forAuxiliaryExecutable: "paceleft-collector")?.resolvingSymlinksInPath().path
            : nil
        if cloud == nil { sync = .notConfigured }
        reload()
        start()
    }

    var isBundled: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    // MARK: Store

    func reload() {
        now = Date()
        let latest = (try? store.loadLatest()) ?? [:]
        items = latest.map { Item(id: $0.key, snapshot: $0.value, account: store.account(of: $0.value), origin: store.origin(slot: $0.key)) }
            .sorted { $0.provider != $1.provider ? $0.provider < $1.provider : $0.id < $1.id }
        statusLine = installer.state()
        statusLineReplaced = installer.wasReplaced()
        launchAtLogin = isBundled && SMAppService.mainApp.status == .enabled
        Task { await sendIfNeeded() }
    }

    func isSent(_ item: Item) -> Bool { sendItems.contains(item.id) }

    /// Turning an account off also takes its value out of iCloud, so the iPhone can tell it stopped.
    func setSent(_ item: Item, _ on: Bool) {
        guard cloud != nil else { return }
        sentIds[item.id] = nil
        lastSent[item.id] = nil
        if on {
            sendItems.insert(item.id)
            removals.remove(item.id)
        } else {
            sendItems.remove(item.id)
            removals.insert(item.id)
        }
        retryAfter = .distantPast
        Task { await sendIfNeeded() }
    }

    /// Takes an account that is no longer used here off the list, and out of iCloud.
    func forget(_ item: Item) {
        if isSent(item) { setSent(item, false) }
        try? store.forget(slot: item.id)
        reload()
    }

    /// Writes observations that changed since the last send, for accounts that are on, and deletes
    /// those turned off. Only plan, windows, observation time and the masked account leave the Mac
    /// (`CompanionPayload`). A failure waits 5 minutes before trying again.
    func sendIfNeeded() async {
        guard let cloud, sync == .idle || isFailed, Date() >= retryAfter else { return }
        func pending() -> [Item] {
            items.filter { sendItems.contains($0.id) && sentIds[$0.id] != $0.snapshot.id && !$0.snapshot.windows.isEmpty }
        }
        guard !pending().isEmpty || !removals.isEmpty else { return }
        sync = .sending
        var source = Self.macSource
        do {
            // Looked up again each time: a switch may change while one is being sent.
            while let slot = removals.first {
                let parts = slot.split(separator: ".", maxSplits: 1).map(String.init)
                if let provider = parts.first.flatMap(Provider.init(rawValue:)) {
                    try await cloud.delete(device: source.deviceId, provider: provider, accountId: parts.count > 1 ? parts[1] : nil)
                }
                if sendItems.contains(slot) { sentIds[slot] = nil }
                removals.remove(slot)
            }
            while let item = pending().first {
                source.account = item.account
                _ = try await cloud.upload(CompanionPayload(item.snapshot, source: source))
                guard sendItems.contains(item.id) else {
                    removals.insert(item.id) // turned off meanwhile; deleted on the next pass
                    continue
                }
                sentIds[item.id] = item.snapshot.id
                lastSent[item.id] = Date()
            }
            sync = .idle
        } catch {
            retryAfter = Date().addingTimeInterval(300)
            sync = .failed(error.safeError.message)
        }
    }

    private var isFailed: Bool { if case .failed = sync { true } else { false } }

    /// Deletes everything this Mac stored in iCloud and turns every account off, so nothing is
    /// uploaded again. The iPhone keeps its own history and last values.
    func deleteFromICloud() async -> String {
        guard let cloud else { return "" }
        sendItems = []
        sentIds = [:]
        lastSent = [:]
        do {
            try await cloud.deleteAll(device: Self.macSource.deviceId)
            removals = []
            return T("Deleted this Mac's data from iCloud and stopped sending. The iPhone keeps its history.",
                     "이 Mac이 iCloud에 올린 데이터를 지우고 보내기를 껐습니다. iPhone의 기록은 남습니다.")
        } catch {
            return error.safeError.message
        }
    }

    private func start() {
        timers.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.reload()
            }
        })
        timers.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.readCodex()
                try? await Task.sleep(for: Self.codexInterval)
            }
        })
        timers.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.readClaude()
                try? await Task.sleep(for: Self.claudeInterval)
            }
        })
        timers.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.readGrok()
                try? await Task.sleep(for: Self.grokInterval)
            }
        })
    }

    // MARK: Codex

    func readCodex() async {
        guard codex != .reading else { return }
        guard let path = CodexProcessChannel.locateCodex() else { codex = .notFound; return }
        codex = .reading
        let store = self.store
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let result: CodexState = await Task.detached {
            var client: CodexAppServerClient?
            let outcome: CodexState
            do {
                let c = CodexAppServerClient(channel: try CodexProcessChannel(codexPath: path))
                client = c
                try await c.initialize(clientVersion: version)
                _ = try await CodexCollector.collectOnce(client: c, store: store)
                outcome = .idle
            } catch let error as CodexAppServerError {
                outcome = .failed(codexMessage(error))
            } catch is NormalizationError {
                outcome = .failed(T("Couldn't read Codex usage from the App Server response.",
                                    "App Server 응답에서 Codex 사용량을 읽지 못했습니다."))
            } catch {
                outcome = .failed(T("Couldn't read Codex usage.", "Codex 사용량을 읽지 못했습니다."))
            }
            await client?.close()
            return outcome
        }.value
        codex = result
        reload()
    }

    // MARK: Grok

    func readGrok() async {
        guard grok != .running else { return }
        guard let path = GrokCLIUsage.locate() else { grok = .notFound; return }
        grok = .running
        let store = self.store
        let outcome: CheckState = await Task.detached {
            do {
                try await GrokCLIUsage.collectOnce(grokPath: path, store: store)
                return .idle
            } catch let error as GrokCLIUsage.Failure {
                switch error {
                case .notFound: return .notFound
                case .timedOut: return .failed(T("grok usage didn't finish in time.", "grok usage가 제때 끝나지 않았습니다."))
                case .exited: return .failed(T("grok usage failed. Check that Grok is up to date and signed in (`grok login`).",
                                               "grok usage가 실패했습니다. Grok이 최신 버전인지, `grok login`으로 로그인되어 있는지 확인하세요."))
                case .noLimits: return .failed(T("grok usage didn't report a weekly limit.", "grok usage가 주간 한도를 알려 주지 않았습니다."))
                }
            } catch {
                return .failed(T("Couldn't store Grok usage.", "Grok 사용량을 저장하지 못했습니다."))
            }
        }.value
        grok = outcome
        reload()
    }

    // MARK: Claude `/usage`

    func readClaude() async {
        guard claude != .running else { return }
        guard let path = ClaudeCLIAccount.locate() else { claude = .notFound; return }
        claude = .running
        let store = self.store
        let outcome: CheckState = await Task.detached {
            do {
                try await ClaudeCLIUsage.collectOnce(claudePath: path, store: store)
                return .idle
            } catch let error as ClaudeCLIUsage.Failure {
                switch error {
                case .notFound: return .notFound
                case .timedOut: return .failed(T("Claude Code's /usage didn't finish in time.", "Claude Code의 /usage가 제때 끝나지 않았습니다."))
                case .unsupportedVersion:
                    return .failed(T("Update Claude Code (`claude update`) so PaceLeft can read its limits every 5 minutes.",
                                     "Claude Code를 업데이트하면(`claude update`) PaceLeft가 5분마다 한도를 읽을 수 있습니다."))
                case .usedModel:
                    return .failed(T("This Claude Code version sent /usage to a model, so PaceLeft stopped running it. It tries again after Claude Code is updated.",
                                     "이 Claude Code 버전은 /usage를 모델에 보내서 PaceLeft가 실행을 멈췄습니다. Claude Code가 업데이트되면 다시 시도합니다."))
                case .exited, .noLimits:
                    return .failed(T("Claude Code didn't report plan limits. Check that you're signed in with a Claude subscription (`claude auth login`).",
                                     "Claude Code가 플랜 한도를 알려 주지 않았습니다. `claude auth login`으로 Claude 구독 계정에 로그인되어 있는지 확인하세요."))
                }
            } catch {
                return .failed(T("Couldn't store Claude usage.", "Claude 사용량을 저장하지 못했습니다."))
            }
        }.value
        claude = outcome
        reload()
    }

    // MARK: Claude status line

    func previewInstall() -> Result<ClaudeStatusLineInstaller.Preview, Error> {
        guard let bundledCollector else { return .failure(InstallerError.notBundled) }
        return Result { try installer.previewInstall(executable: bundledCollector) }
    }

    func previewUninstall() -> Result<ClaudeStatusLineInstaller.Preview, Error> {
        Result { try installer.previewUninstall() }
    }

    /// Returns a message for the user (what changed and where the backup is).
    func installStatusLine() -> Result<String, Error> {
        guard let bundledCollector else { return .failure(InstallerError.notBundled) }
        defer { reload() }
        return Result {
            let backup = try installer.install(executable: bundledCollector)
            return Self.doneMessage(T("Installed. Usage arrives with Claude Code's next status line update.",
                                      "설치했습니다. Claude Code가 다음에 상태 표시줄을 갱신할 때부터 사용량이 들어옵니다."),
                                    backup: backup)
        }
    }

    /// Keeps the status line another tool set and stops the notice.
    func keepReplacedStatusLine() {
        try? installer.forgetReplaced()
        reload()
    }

    func uninstallStatusLine() -> Result<String, Error> {
        defer { reload() }
        return Result {
            let backup = try installer.uninstall()
            return Self.doneMessage(T("Restored your previous status line. Stored usage is kept.",
                                      "이전 상태 표시줄로 되돌렸습니다. 저장된 사용량은 그대로입니다."), backup: backup)
        }
    }

    private static func doneMessage(_ text: String, backup: URL?) -> String {
        guard let backup else { return text }
        return text + "\n" + T("Backup: ", "백업: ") + backup.path
    }

    enum InstallerError: Error { case notBundled }

    static func message(for error: Error) -> String {
        switch error {
        case InstallerError.notBundled:
            T("Run PaceLeft from its app bundle to install the status line.",
              "상태 표시줄은 PaceLeft 앱 번들에서 실행할 때만 설치할 수 있습니다.")
        case ClaudeSettingsEditor.EditError.settingsNotAnObject:
            T("Claude Code settings aren't a JSON object. Nothing was changed.",
              "Claude Code 설정이 JSON 객체가 아닙니다. 아무것도 바꾸지 않았습니다.")
        case ClaudeSettingsEditor.EditError.notInstalled:
            T("PaceLeft isn't set as the status line. Nothing was changed.",
              "PaceLeft가 상태 표시줄로 설정되어 있지 않습니다. 아무것도 바꾸지 않았습니다.")
        case ClaudeSettingsEditor.EditError.modifiedSinceInstall:
            T("The status line was changed after PaceLeft was installed. Nothing was changed.",
              "설치 후 상태 표시줄이 바뀌었습니다. 아무것도 바꾸지 않았습니다.")
        default:
            T("Couldn't update Claude Code settings. Nothing was changed.",
              "Claude Code 설정을 바꾸지 못했습니다. 아무것도 바꾸지 않았습니다.")
        }
    }

    // MARK: Login item

    func setLaunchAtLogin(_ on: Bool) -> String? {
        guard isBundled else { return T("Available only from the app bundle.", "앱 번들에서만 쓸 수 있습니다.") }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            reload()
            return nil
        } catch {
            reload()
            return T("Couldn't change the login item. Check System Settings > General > Login Items.",
                     "로그인 항목을 바꾸지 못했습니다. 시스템 설정 > 일반 > 로그인 항목을 확인하세요.")
        }
    }

    // MARK: Display helpers

    /// Lowest remaining percent among current primary windows, for the menu bar title.
    var menuBarPercent: Int? {
        let values = items.flatMap(\.snapshot.windows)
            .filter { $0.isPrimary && !$0.isDetail && ($0.resetsAt.map { $0 > now } ?? true) }
            .compactMap(\.remainingPercent)
        return values.min().map { Int($0.rounded(.down)) }
    }
}
