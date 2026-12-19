import Foundation
@testable import PaceLeftKit

/// A clock tests can move.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ d: Date) { value = d }
    var now: Date { lock.withLock { value } }
    func advance(_ s: TimeInterval) { lock.withLock { value = value.addingTimeInterval(s) } }
}

func tempDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("paceleft-tests-\(UUID().uuidString)")
}

extension MacSource {
    static func test(_ device: UUID = UUID(), name: String = "Mac mini", account: String? = nil, label: String? = nil) -> MacSource {
        MacSource(deviceId: device, deviceName: name, account: account.map { MacAccount(id: $0, label: label) })
    }
}

extension Connection {
    static func test(_ provider: Provider, alias: String? = nil, createdAt: Date = Date(timeIntervalSince1970: 0),
                     showInWidget: Bool = true) -> Connection {
        var c = Connection(provider: provider, source: .test(), createdAt: createdAt)
        c.alias = cleanAlias(alias)
        c.showInWidget = showInWidget
        return c
    }
}

extension ProviderState {
    /// For tests with one account per provider.
    init(provider: Provider, accountId: String, status: FetchStatus, lastAttemptAt: Date? = nil, lastSuccessAt: Date? = nil,
         freshForSeconds: Int = 900, snapshot: UsageSnapshot? = nil, error: SafeError? = nil) {
        self.init(provider: provider, accountId: accountId, status: status, lastAttemptAt: lastAttemptAt,
                  lastSuccessAt: lastSuccessAt, freshForSeconds: freshForSeconds, snapshot: snapshot, error: error,
                  connectionId: "one")
    }
}
