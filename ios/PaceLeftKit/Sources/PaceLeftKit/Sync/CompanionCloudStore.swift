#if canImport(CloudKit)
import CloudKit
import Foundation

/// The user's iCloud private database as the link between the Mac app and the iPhone. One record per
/// Mac, provider and account in a custom zone (`<Mac id>.<provider>.<account hash>`, without the last
/// part when the account is unknown). The payload sits in an encrypted field, so Apple stores it
/// end-to-end encrypted when the account allows. No public database, no sharing, no server of ours.
public actor CompanionCloudStore: CompanionSource {
    public static let zoneName = "PaceLeft"
    public static let recordType = "UsageObservation"
    static let payloadKey = "payload"

    private let containerIdentifier: String
    private var zoneReady = false
    /// Providers whose record without an account was removed once the account became known.
    private var unknownRemoved: Set<Provider> = []

    public init(containerIdentifier: String) {
        self.containerIdentifier = containerIdentifier
    }

    /// From the bundle's `PaceLeftICloudContainer` Info.plist key; nil when the build has none.
    public static func fromBundle(_ bundle: Bundle = .main) -> CompanionCloudStore? {
        guard let id = bundle.object(forInfoDictionaryKey: "PaceLeftICloudContainer") as? String,
              id.hasPrefix("iCloud.") else { return nil }
        return CompanionCloudStore(containerIdentifier: id)
    }

    private var database: CKDatabase { CKContainer(identifier: containerIdentifier).privateCloudDatabase }
    private var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: Self.zoneName, ownerName: CKCurrentUserDefaultName) }
    private func recordID(_ device: UUID, _ provider: Provider, _ accountId: String?) -> CKRecord.ID {
        CKRecord.ID(recordName: Self.recordName(device, provider, accountId), zoneID: zoneID)
    }

    static func recordName(_ device: UUID, _ provider: Provider, _ accountId: String?) -> String {
        ([device.uuidString, provider.rawValue] + [accountId].compactMap { $0 }).joined(separator: ".")
    }

    /// The payload of a record, if it is valid and filed under its own Mac, provider and account.
    static func payload(_ data: Data, recordName: String) -> CompanionPayload? {
        guard let p = try? CompanionPayload.decode(data),
              recordName == Self.recordName(p.source.deviceId, p.provider, p.source.account?.id) else { return nil }
        return p
    }

    public func accountAvailable() async -> Bool {
        (try? await CKContainer(identifier: containerIdentifier).accountStatus()) == .available
    }

    // MARK: Receive

    public func fetchAll() async throws(CompanionSyncError) -> [CompanionPayload] {
        try await requireAccount()
        var out: [CompanionPayload] = []
        var token: CKServerChangeToken?
        do {
            // Zone changes from the start list every record without needing a query index.
            while true {
                let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token,
                                                                desiredKeys: [Self.payloadKey])
                for (id, result) in page.modificationResultsByID {
                    guard case .success(let change) = result,
                          let data = change.record.encryptedValues[Self.payloadKey] as? Data,
                          let payload = Self.payload(data, recordName: id.recordName) else { continue }
                    out.append(payload)
                }
                token = page.changeToken
                if !page.moreComing { break }
            }
        } catch {
            // The zone doesn't exist until a Mac first uploads.
            if let ck = error as? CKError, ck.code == .zoneNotFound { return [] }
            throw Self.map(error)
        }
        return out
    }

    // MARK: Send (Mac)

    /// Saves the payload unless the stored one is the same or newer. Returns true when it wrote.
    @discardableResult
    public func upload(_ payload: CompanionPayload) async throws(CompanionSyncError) -> Bool {
        try await requireAccount()
        let data: Data
        do { data = try payload.encoded() } catch { throw .failed(code: -1) }
        try await ensureZone()
        let id = recordID(payload.source.deviceId, payload.provider, payload.source.account?.id)
        do {
            let record: CKRecord
            do {
                record = try await database.record(for: id)
                if let existing = record.encryptedValues[Self.payloadKey] as? Data,
                   let stored = try? CompanionPayload.decode(existing, expected: payload.provider),
                   stored.observedAt >= payload.observedAt { return false }
            } catch let ck as CKError where ck.code == .unknownItem {
                record = CKRecord(recordType: Self.recordType, recordID: id)
            }
            record.encryptedValues[Self.payloadKey] = data
            _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged)
            if payload.source.account != nil, !unknownRemoved.contains(payload.provider) {
                let old = recordID(payload.source.deviceId, payload.provider, nil)
                if (try? await database.modifyRecords(saving: [], deleting: [old])) != nil { unknownRemoved.insert(payload.provider) }
            }
            return true
        } catch let ck as CKError where ck.code == .serverRecordChanged {
            return false // another device wrote first; its value wins this round
        } catch let error as CompanionSyncError {
            throw error
        } catch {
            throw Self.map(error)
        }
    }

    /// Removes what one Mac stored in iCloud. Other Macs' records stay.
    public func deleteAll(device: UUID) async throws(CompanionSyncError) {
        try await requireAccount()
        do {
            var names: [CKRecord.ID] = []
            var token: CKServerChangeToken?
            while true {
                let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: [])
                names += page.modificationResultsByID.keys.filter { $0.recordName.hasPrefix(device.uuidString + ".") }
                token = page.changeToken
                if !page.moreComing { break }
            }
            if !names.isEmpty { try await delete(names) }
        } catch let ck as CKError where ck.code == .zoneNotFound {
            return
        } catch {
            throw Self.map(error)
        }
    }

    /// Removes one account's record of one Mac.
    public func delete(device: UUID, provider: Provider, accountId: String?) async throws(CompanionSyncError) {
        try await requireAccount()
        do {
            try await delete([recordID(device, provider, accountId)])
        } catch let ck as CKError where ck.code == .zoneNotFound {
            return
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: Helpers

    /// Deletes records and reports a record that couldn't be deleted; one already gone is fine.
    private func delete(_ ids: [CKRecord.ID]) async throws {
        let result = try await database.modifyRecords(saving: [], deleting: ids)
        for case .failure(let error) in result.deleteResults.values {
            if (error as? CKError)?.code != .unknownItem { throw error }
        }
    }

    private func ensureZone() async throws(CompanionSyncError) {
        guard !zoneReady else { return }
        do {
            _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
            zoneReady = true
        } catch {
            throw Self.map(error)
        }
    }

    private func requireAccount() async throws(CompanionSyncError) {
        let status: CKAccountStatus
        do { status = try await CKContainer(identifier: containerIdentifier).accountStatus() } catch { throw Self.map(error) }
        switch status {
        case .available: return
        case .temporarilyUnavailable, .couldNotDetermine: throw .unavailable
        default: throw .noAccount
        }
    }

    static func map(_ error: Error) -> CompanionSyncError {
        guard let ck = error as? CKError else { return .unavailable }
        switch ck.code {
        case .notAuthenticated, .permissionFailure, .managedAccountRestricted, .accountTemporarilyUnavailable:
            return ck.code == .accountTemporarilyUnavailable ? .unavailable : .noAccount
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy:
            return .unavailable
        case .badContainer, .missingEntitlement:
            return .notConfigured
        default:
            return .failed(code: ck.code.rawValue)
        }
    }
}
#endif
