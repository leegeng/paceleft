#if canImport(CloudKit)
import CloudKit
import Foundation

/// The user's iCloud private database as the link between the Mac app and the iPhone. One record per
/// Mac, provider and account in a custom zone (`<Mac id>.<provider>.<account hash>`, without the last
/// part when the account is unknown). The payload sits in an encrypted field, so Apple stores it
/// end-to-end encrypted when the account allows. One more record holds the salt the user's Macs share
/// (`SharedSalt`). No public database, no sharing, no server of ours.
public actor CompanionCloudStore: CompanionSource, CompanionCloud {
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
    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    /// The payload of a record, if it is valid and filed under its own Mac, provider and account.
    static func payload(_ data: Data, recordName: String) -> CompanionPayload? {
        guard let p = try? CompanionPayload.decode(data),
              recordName == CompanionRecordName.usage(p.source.deviceId, p.provider, p.source.account?.id) else { return nil }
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

    @discardableResult
    public func upload(_ payload: CompanionPayload) async throws(CompanionSyncError) -> Bool {
        try await requireAccount()
        try await ensureZone()
        let id = recordID(CompanionRecordName.usage(payload.source.deviceId, payload.provider, payload.source.account?.id))
        do {
            let wrote = try await write(payload, to: id)
            if payload.source.account != nil, !unknownRemoved.contains(payload.provider) {
                let old = recordID(CompanionRecordName.usage(payload.source.deviceId, payload.provider, nil))
                if (try? await delete([old])) != nil { unknownRemoved.insert(payload.provider) }
            }
            return wrote
        } catch let error as CompanionSyncError {
            throw error
        } catch {
            throw Self.map(error)
        }
    }

    private func write(_ payload: CompanionPayload, to id: CKRecord.ID) async throws -> Bool {
        for _ in 0..<3 {
            let record: CKRecord
            var next = payload
            do {
                record = try await database.record(for: id)
                if let data = record.encryptedValues[Self.payloadKey] as? Data,
                   let stored = try? CompanionPayload.decode(data, expected: payload.provider) {
                    guard let update = payload.update(of: stored) else { return false }
                    next = update
                }
            } catch let ck as CKError where ck.code == .unknownItem {
                record = CKRecord(recordType: Self.recordType, recordID: id)
            }
            do { record.encryptedValues[Self.payloadKey] = try next.encoded() } catch { throw CompanionSyncError.failed(code: -1) }
            // false: written by someone else since it was read. Look again.
            if try await save(record) { return true }
        }
        throw CompanionSyncError.unavailable
    }

    public func recordNames() async throws(CompanionSyncError) -> [String] {
        try await requireAccount()
        var names: Set<String> = []
        do {
            var token: CKServerChangeToken?
            while true {
                let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: [])
                names.formUnion(page.modificationResultsByID.keys.map(\.recordName))
                names.subtract(page.deletions.map(\.recordID.recordName))
                token = page.changeToken
                if !page.moreComing { break }
            }
        } catch let ck as CKError where ck.code == .zoneNotFound {
            return []
        } catch {
            throw Self.map(error)
        }
        return names.sorted()
    }

    public func deleteRecords(_ names: [String]) async throws(CompanionSyncError) {
        try await requireAccount()
        do {
            try await delete(names.map(recordID))
        } catch let ck as CKError where ck.code == .zoneNotFound {
            return
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: Shared salt (Mac)

    public func readSalt() async throws(CompanionSyncError) -> Data? {
        try await requireAccount()
        // With the zone in place, "unknown item" is the only answer that means there is no salt.
        try await ensureZone()
        let record: CKRecord
        do {
            record = try await database.record(for: recordID(SharedSalt.recordName))
        } catch let ck as CKError where ck.code == .unknownItem {
            return nil
        } catch {
            if let ck = error as? CKError, ck.code == .zoneNotFound || ck.code == .userDeletedZone { zoneReady = false }
            throw Self.map(error)
        }
        guard let data = record.encryptedValues[Self.payloadKey] as? Data, let salt = SharedSalt.decode(data) else {
            throw .failed(code: -2) // there is one, but it can't be read: never replace it
        }
        return salt
    }

    public func createSalt(_ salt: Data) async throws(CompanionSyncError) -> Bool {
        try await requireAccount()
        try await ensureZone()
        // A new record has no change tag, so the server refuses it if the name is taken.
        let record = CKRecord(recordType: Self.recordType, recordID: recordID(SharedSalt.recordName))
        do {
            record.encryptedValues[Self.payloadKey] = try SharedSalt.encode(salt)
            return try await save(record)
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: Helpers

    /// Saves one record if it is unchanged on the server. Returns false when it isn't.
    private func save(_ record: CKRecord) async throws -> Bool {
        do {
            let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged)
            return try Self.saved(result.saveResults[record.recordID].map { $0.map { _ in } })
        } catch let ck as CKError where ck.code == .serverRecordChanged {
            return false
        }
    }

    /// A save can succeed as a whole while the record in it failed, so its own result decides.
    static func saved(_ result: Result<Void, Error>?) throws -> Bool {
        switch result {
        case .success: return true
        case .failure(let error as CKError) where error.code == .serverRecordChanged: return false
        case .failure(let error): throw error
        case nil: throw CompanionSyncError.unavailable
        }
    }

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
        if let error = error as? CompanionSyncError { return error }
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
