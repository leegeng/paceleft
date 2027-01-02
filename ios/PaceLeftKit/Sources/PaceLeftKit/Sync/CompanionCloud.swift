import Foundation

/// What the Mac app does with the user's iCloud private database. `CompanionCloudStore` implements
/// it; tests use an in-memory one.
public protocol CompanionCloud: Sendable {
    /// Saves the payload unless the stored one already says the same or more. Returns whether it wrote.
    /// When it returns, a record for the payload's account is in iCloud.
    @discardableResult
    func upload(_ payload: CompanionPayload) async throws(CompanionSyncError) -> Bool
    /// The name of every record there, from every Mac.
    func recordNames() async throws(CompanionSyncError) -> [String]
    /// Deletes records. One already gone is fine; any other record that stays is an error.
    func deleteRecords(_ names: [String]) async throws(CompanionSyncError)
    /// The shared salt. nil only when iCloud answered that there is none: anything else is an error,
    /// so that being offline is never taken for "none yet".
    func readSalt() async throws(CompanionSyncError) -> Data?
    /// Saves the shared salt if there is none. Returns false, changing nothing, when there is one.
    func createSalt(_ salt: Data) async throws(CompanionSyncError) -> Bool
}

/// The salt all Macs on one iCloud account hash accounts with, as its record holds it.
///
/// It lives next to the usage records, in the same record type and encrypted field. Its name has no
/// Mac id in it, and its content is no `CompanionPayload`, so readers of usage records skip it.
public struct SharedSalt: Codable, Equatable, Sendable {
    public static let recordName = "account-salt"
    public static let length = 32

    var accountSalt: Data

    static func encode(_ salt: Data) throws -> Data { try JSONEncoder().encode(SharedSalt(accountSalt: salt)) }

    /// nil when this isn't a salt record this version can use.
    static func decode(_ data: Data) -> Data? {
        guard let salt = try? JSONDecoder().decode(SharedSalt.self, from: data).accountSalt, salt.count == length else { return nil }
        return salt
    }
}

extension CompanionCloud {
    /// The salt every Mac uses: the one in iCloud, or `local` once it is saved there. When two Macs
    /// save at the same moment, one wins and the other reads the winner's.
    public func sharedSalt(orCreateFrom local: @Sendable () throws -> Data) async throws -> Data {
        for _ in 0..<3 {
            if let salt = try await readSalt() { return salt }
            let mine = try local()
            if try await createSalt(mine) { return mine }
        }
        throw CompanionSyncError.unavailable
    }

    /// Removes one account's record of one Mac.
    public func delete(device: UUID, provider: Provider, accountId: String?) async throws(CompanionSyncError) {
        try await deleteRecords([CompanionRecordName.usage(device, provider, accountId)])
    }

    /// Removes what one Mac stored in iCloud, then the shared salt if no other Mac has anything there.
    public func deleteAll(device: UUID) async throws(CompanionSyncError) {
        let mine = try await recordNames().filter { CompanionRecordName.belongs($0, to: device) }
        if !mine.isEmpty { try await deleteRecords(mine) }
        // Looked up again: another Mac may have started sending meanwhile.
        let left = try await recordNames()
        if left.contains(SharedSalt.recordName), left.allSatisfy({ $0 == SharedSalt.recordName }) {
            try await deleteRecords([SharedSalt.recordName])
        }
    }
}

public enum CompanionRecordName {
    /// `<Mac id>.<provider>.<account hash>`, without the last part when the account is unknown.
    public static func usage(_ device: UUID, _ provider: Provider, _ accountId: String?) -> String {
        ([device.uuidString, provider.rawValue] + [accountId].compactMap { $0 }).joined(separator: ".")
    }

    static func belongs(_ name: String, to device: UUID) -> Bool { name.hasPrefix(device.uuidString + ".") }
}
