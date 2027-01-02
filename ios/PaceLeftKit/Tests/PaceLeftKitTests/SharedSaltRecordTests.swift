import CloudKit
import Foundation
@testable import PaceLeftKit
import Testing

@Suite("Shared salt record")
struct SharedSaltRecordTests {
    private let salt = Data(repeating: 7, count: 32)
    private let mac = MacSource(deviceId: UUID(), deviceName: "Mac", account: MacAccount(id: "bb", label: nil))

    private func payload(at seconds: TimeInterval, previous: [String]? = nil) -> CompanionPayload {
        CompanionPayload(source: mac, provider: .claude, observationId: UUID(), plan: nil,
                         observedAt: Date(timeIntervalSince1970: 1_790_000_000 + seconds),
                         windows: [UsageWindow(id: "claude.five_hour", label: "5h", kind: .shortTerm, scope: "all", durationSeconds: 18_000,
                                 usedPercent: 1, remainingPercent: 99, resetsAt: nil, isPrimary: true)],
                         previousAccountIds: previous)
    }

    @Test func readersOfUsageSkipIt() throws {
        let data = try SharedSalt.encode(salt)
        #expect(SharedSalt.decode(data) == salt)
        #expect(throws: CompanionPayload.DecodeError.malformed) { try CompanionPayload.decode(data) }
        #expect(CompanionCloudStore.payload(data, recordName: SharedSalt.recordName) == nil)
        #expect(UUID(uuidString: String(SharedSalt.recordName.split(separator: ".")[0])) == nil) // no usage record's name
        #expect(!CompanionRecordName.belongs(SharedSalt.recordName, to: mac.deviceId))
    }

    @Test func anythingElseIsNotASalt() throws {
        #expect(SharedSalt.decode(try SharedSalt.encode(Data(repeating: 7, count: 16))) == nil)
        #expect(SharedSalt.decode(try payload(at: 0).encoded()) == nil)
        #expect(SharedSalt.decode(Data()) == nil)
    }

    @Test func theRecordsOwnResultDecides() throws {
        #expect(try CompanionCloudStore.saved(.success(())))
        #expect(try !CompanionCloudStore.saved(.failure(CKError(.serverRecordChanged))))
        #expect(throws: CKError.self) { try CompanionCloudStore.saved(.failure(CKError(.networkFailure))) }
        #expect(throws: CompanionSyncError.unavailable) { try CompanionCloudStore.saved(nil) }
    }

    @Test func aRecordIsWrittenAgainToNameEarlierIds() throws {
        let stored = payload(at: 0)
        #expect(stored.update(of: stored) == nil)
        #expect(payload(at: -60).update(of: stored) == nil)
        let newer = payload(at: 60)
        #expect(newer.update(of: stored) == newer)

        var same = stored
        same.previousAccountIds = ["aa"]
        #expect(same.update(of: stored) == same)
        // Newer values stay; only the ids are added.
        let late = try #require(payload(at: -60, previous: ["aa"]).update(of: stored))
        #expect(late == same)
        #expect(payload(at: 60).update(of: same)?.previousAccountIds == ["aa"])
    }
}
