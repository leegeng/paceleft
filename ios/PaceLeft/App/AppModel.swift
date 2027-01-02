import PaceLeftKit
import Foundation
import Observation

/// UI state. Shows the cache immediately, then refreshes; polls about every 5 minutes while active.
@MainActor
@Observable
final class AppModel {
    /// Keyed by `Connection.key`.
    private(set) var states: [String: ProviderState] = [:]
    private(set) var isRefreshing = false
    /// Accounts turned on here, in dashboard order (several per provider are allowed).
    private(set) var connections: [Connection] = []
    var message: String?
    /// Navigation by connection key, driven by taps and deep links.
    var path: [String] = []
    var showSettings = false
    /// Ring (default) or bar, for the app and the widget.
    var chartStyle: ChartStyle = ChartStyle.load(from: AppEnvironment.sharedDefaults()) {
        didSet {
            guard chartStyle != oldValue, !isMock else { return }
            chartStyle.save(to: AppEnvironment.sharedDefaults())
            reloadWidgets()
        }
    }
    var now = Date()
    /// Every account in iCloud with the Macs that report it, from the last successful read.
    private(set) var macFeeds: [MacFeed] = []
    /// Whether iCloud was read since launch: nil not yet, false when the last read failed.
    private(set) var macFeedsRead: Bool?
    /// Old links and open screens of a merged account lead to the one that stayed.
    private var connectionMap = ConnectionMap()

    let env: AppEnvironment?
    let startupError: String?
    private var pollTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?

    convenience init() {
        self.init(AppEnvironment.make)
        RefreshUsageIntent.handler = { [weak self] in await self?.widgetRefresh() }
    }

    /// For the sample view. Never answers the widget's refresh button.
    convenience init(sample: Void) { self.init(AppEnvironment.sample) }

    private init(_ make: () throws -> AppEnvironment) {
        do {
            env = try make()
            startupError = nil
        } catch {
            env = nil
            startupError = String(localized: "Can't open storage. Please restart the app.")
        }
        reloadConnections()
        loadCache()
    }

    var isMock: Bool { env?.isMock ?? false }

    /// Every connected account in dashboard order, with a placeholder state before its first attempt.
    var cards: [(connection: Connection, state: ProviderState)] {
        connections.map { c in
            (c, states[c.key] ?? ProviderState(provider: c.provider, accountId: "", status: .error, connectionId: c.id))
        }
    }

    func connection(key: String) -> Connection? {
        let key = connectionMap.resolve(key, known: Set(connections.map(\.key)))
        return connections.first { $0.key == key }
    }
    func connections(of provider: Provider) -> [Connection] { connections.filter { $0.provider == provider } }
    func state(_ connection: Connection) -> ProviderState? { states[connection.key] }
    var hasConnections: Bool { !connections.isEmpty }
    /// Whether this build can receive from the Mac at all (it has an iCloud container).
    var companionAvailable: Bool { env?.companion != nil }

    // MARK: Lifecycle

    func becameActive() {
        Task {
            await syncCacheWithConnections()
            loadCache()
            await refresh(trigger: .launch)
        }
        startPolling()
    }

    func enteredBackground() {
        if hasConnections && !isMock { BackgroundRefresh.schedule() }
        pollTask?.cancel()
        pollTask = nil
        clockTask?.cancel()
        clockTask = nil
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let jitter = Double.random(in: -15...15)
                try? await Task.sleep(for: .seconds(300 + jitter))
                guard !Task.isCancelled else { return }
                await self?.refresh(trigger: .poll)
            }
        }
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.now = Date()
            }
        }
    }

    // MARK: Refresh

    func refresh(trigger: RefreshTrigger = .manual) async {
        isRefreshing = true
        defer { isRefreshing = false }
        let changed = await readMacs(trigger: trigger)
        now = Date()
        loadCache()
        // Ask the widget to reload only after a new cache write.
        if changed { reloadWidgets() }
    }

    /// Reads what the Macs put in iCloud for the accounts turned on here. `discover` also reads when
    /// none is, to list what can be turned on (Settings). Returns whether the cache changed.
    private func readMacs(trigger: RefreshTrigger, discover: Bool = false) async -> Bool {
        guard let env, let source = env.companion else { return false }
        let connections = env.connections.all()
        guard discover || !connections.isEmpty else { return false }
        let result = await env.coordinator.refresh(from: source, connections: connections, trigger: trigger)
        for c in result.updated { _ = try? env.connections.replace(c) }
        // Always: another refresh may have merged accounts while this one ran.
        reloadConnections()
        if result.succeeded { macFeeds = result.feeds }
        macFeedsRead = result.succeeded
        return !result.states.isEmpty
    }

    /// Looks up what the Macs offer, when Settings opens.
    func discoverMacs() async {
        if await readMacs(trigger: .manual, discover: true) { reloadWidgets() }
        now = Date()
        loadCache()
    }

    /// What the Settings list shows: everything in iCloud, plus accounts that are on here but that no
    /// Mac sends any more (no observation time), so they can be turned off.
    var macItems: [(feed: MacFeed, sending: Bool)] {
        let gone = connections.compactMap { c -> MacFeed? in
            guard !macFeeds.contains(where: { $0.provider == c.provider && $0.source.isSameSource(as: c.source) }) else { return nil }
            return .init(provider: c.provider, source: c.source, observedAt: state(c)?.lastSuccessAt ?? .distantPast)
        }
        return macFeeds.map { ($0, true) } + gone.map { ($0, false) }
    }

    /// Names of the Macs that report an account, newest first; the one it was turned on with if none does.
    func macNames(_ connection: Connection) -> String {
        let feed = macFeeds.first { $0.provider == connection.provider && $0.source.isSameSource(as: connection.source) }
        return feed.map { $0.macs.map(\.deviceName).formatted(.list(type: .and, width: .narrow)) } ?? connection.source.deviceName
    }

    /// The connection that shows an account, if it is turned on.
    func connection(of feed: MacFeed) -> Connection? {
        connections.first { $0.provider == feed.provider && feed.source.isSameSource(as: $0.source) }
    }

    /// Turns one account on or off here. History is kept either way.
    func setReceive(_ feed: MacFeed, _ on: Bool) async {
        guard let env, env.companion != nil, (connection(of: feed) != nil) != on else { return }
        do {
            if let current = connection(of: feed) {
                try env.connections.remove(key: current.key)
                await env.coordinator.remove(current)
                path.removeAll { connection(key: $0)?.key == current.key }
            } else {
                try env.connections.upsert(Connection(provider: feed.provider, source: feed.source))
            }
        } catch {
            message = String(localized: "Couldn't save the account list.")
        }
        reloadConnections()
        if on { await refresh() } else { loadCache() }
        reloadWidgets()
    }

    /// Drops removed accounts from the shared cache (the widget reads only the cache), then restores
    /// the others from history if the cache was lost. Also drops history past its retention.
    private func syncCacheWithConnections() async {
        guard let env else { return }
        // Finishes an interrupted migration first, so that no value still to be moved is dropped.
        let migrated = (try? await env.migrator.migrate()) ?? true
        if migrated { reloadConnections() }
        let known = env.connections.all()
        let changed = ((try? await env.coordinator.reconcile(known)) ?? false) || migrated
        try? await env.coordinator.restoreCacheFromHistory(known)
        if changed { reloadWidgets() }
        _ = try? await env.history.prune(now: Date())
    }

    /// Background task body. Runs even if no window is on screen.
    func backgroundRefresh() async {
        defer { BackgroundRefresh.schedule() }
        guard let env, !isMock else { return }
        await env.diagnostics.append(DiagnosticEvent(at: Date(), kind: .backgroundTask))
        await syncCacheWithConnections()
        await refresh(trigger: .background)
        if Task.isCancelled { await env.diagnostics.append(DiagnosticEvent(at: Date(), kind: .backgroundExpired)) }
    }

    /// Widget refresh button (RefreshUsageIntent). May run with no window on screen, like the
    /// background task.
    func widgetRefresh() async {
        guard !isMock else { return }
        await syncCacheWithConnections()
        reloadConnections()
        await refresh(trigger: .widget)
        // The widget reloads its timeline after the intent returns; this covers other widgets too.
        reloadWidgets()
    }

    private func reloadWidgets() {
        if !isMock { BackgroundRefresh.reloadWidgets() }
    }

    // MARK: Diagnostics

    func diagnosticsSummary(window: TimeInterval) async -> DiagnosticsSummary? {
        guard let env else { return nil }
        return DiagnosticsSummary.make(await env.diagnostics.events(), now: Date(), window: window,
                                       accounts: macFeedsRead == nil ? nil : AccountContribution.list(connections, feeds: macFeeds))
    }

    func clearDiagnostics() async {
        await env?.diagnostics.clear()
    }

    func open(_ link: DeepLink) {
        showSettings = false
        switch link {
        case .dashboard: path = []
        case .provider(let p): path = connections(of: p).first.map { [$0.key] } ?? []
        case .connection(let p, let id):
            let key = Connection.key(p, id)
            path = connection(key: key).map { [$0.key] } ?? []
        }
    }

    func loadCache() {
        guard let env else { return }
        do {
            guard let envelope = try env.cache.read() else { return }
            // Only accounts in the connection list are shown, even if the cache still has others.
            let known = Set(connections.map(\.key))
            var map: [String: ProviderState] = [:]
            for s in envelope.providers where known.contains(s.connectionKey) { map[s.connectionKey] = s }
            states = map
        } catch SnapshotCacheError.unsupportedSchema {
            message = String(localized: "Saved data is from a newer version. Please update the app.")
        } catch {
            message = String(localized: "Couldn't read the cache.")
        }
    }

    private func reloadConnections() {
        connectionMap = (env?.connections.fileURL.deletingLastPathComponent()).map(ConnectionMap.read) ?? ConnectionMap()
        connections = env?.connections.all() ?? []
    }

    // MARK: Connections

    func rename(_ connection: Connection, alias: String?) {
        guard let env else { return }
        var c = connection
        c.alias = Connection.cleanAlias(alias)
        _ = try? env.connections.replace(c)
        reloadConnections()
        reloadWidgets()
    }

    func setShowInWidget(_ connection: Connection, _ show: Bool) {
        guard let env else { return }
        var c = connection
        c.showInWidget = show
        _ = try? env.connections.replace(c)
        reloadConnections()
        reloadWidgets()
    }

    func deleteHistory() async {
        guard let env else { return }
        do {
            try await env.history.deleteHistory()
            message = String(localized: "History deleted.")
        } catch { message = String(localized: "Couldn't delete history.") }
    }

    func clearCache() {
        guard let env else { return }
        try? env.cache.clear()
        states = [:]
        loadCache()
        reloadWidgets()
        message = String(localized: "Cache cleared. It refills on the next refresh.")
    }
}
