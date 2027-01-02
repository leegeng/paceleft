import Foundation
import PaceLeftKit
import SwiftData

/// Wiring of the shared module for this process. Only the app refreshes and writes.
struct AppEnvironment: Sendable {
    let coordinator: RefreshCoordinator
    let history: HistoryStore
    let cache: SnapshotCache
    let diagnostics: DiagnosticsLog
    let connections: ConnectionStore
    let migrator: ConnectionMigrator
    /// The user's iCloud private database. nil in builds without an iCloud container: CloudKit is
    /// never touched there.
    let companion: CompanionSource?
    let isMock: Bool

    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "PaceLeftAppGroup") as? String

    /// Display preferences shared with the widget (no usage values).
    static func sharedDefaults() -> UserDefaults { ChartStyle.sharedDefaults(appGroup: appGroup) }

    static func make() throws -> AppEnvironment {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PaceLeftMock") { return try sample() }
        #endif
        let directory = sharedDirectory()
        let historyDir = directory.appendingPathComponent("History", isDirectory: true)
        try FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        return make(directory: directory,
                    container: try HistorySchema.container(url: historyDir.appendingPathComponent("history.store")),
                    companion: CompanionCloudStore.fromBundle(), isMock: false)
    }

    private static func make(directory: URL, container: ModelContainer, companion: CompanionSource?, isMock: Bool) -> AppEnvironment {
        let history = HistoryStore(modelContainer: container)
        let cache = SnapshotCache(directory: directory)
        let diagnostics = DiagnosticsLog.inDirectory(directory)
        let connections = ConnectionStore(directory: directory)
        let migrator = ConnectionMigrator(connections: connections, history: history, cache: cache)
        return AppEnvironment(coordinator: RefreshCoordinator(history: history, cache: cache, diagnostics: diagnostics,
                                                              migrator: migrator),
                              history: history, cache: cache, diagnostics: diagnostics,
                              connections: connections, migrator: migrator, companion: companion, isMock: isMock)
    }

    /// App Group container when provisioned (device builds with a team), else Application Support.
    private static func sharedDirectory() -> URL {
        if let appGroup, !appGroup.isEmpty,
           let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            return url
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PaceLeft", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support
    }

    /// Sample data only, in a temporary folder emptied each time, never the real stores.
    static func sample() throws -> AppEnvironment {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("paceleft-sample", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let env = make(directory: directory, container: try HistorySchema.inMemoryContainer(), companion: SampleSource(), isMock: true)
        try env.connections.save(SampleSource.connections)
        return env
    }
}
