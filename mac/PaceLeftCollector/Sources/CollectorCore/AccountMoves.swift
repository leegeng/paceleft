import PaceLeftKit
import Foundation

/// What this Mac remembers from before it took another Mac's salt (`account-moves.json`). There is no
/// file, and nothing here applies, on a Mac that still uses its first salt.
///
/// Ids can't be converted: only what the provider says about an account gives both its old and its new
/// id, and that is never stored. So an account moves the next time it is observed, by hashing it with
/// the earlier salts too. One that isn't observed again keeps its old id.
struct AccountMoves: Codable, Equatable {
    struct Move: Codable, Equatable {
        var provider: Provider
        var from: String
        var to: String
    }

    var version = 1
    /// Salts used before the current one, oldest first.
    var retiredSalts: [Data] = []
    /// Ids made with a retired salt that this Mac stored something under.
    var used: Set<String> = []
    /// Ids made with the current salt.
    var issued: Set<String> = []
    private(set) var moves: [Move] = []

    /// Whether the id was made with a retired salt and hasn't moved.
    func isStale(_ provider: Provider, _ id: String) -> Bool {
        !retiredSalts.isEmpty && id != ObservationStore.unknownAccount && !issued.contains(id) && resolve(provider, id) == id
    }

    func resolve(_ provider: Provider, _ id: String) -> String {
        moves.first { $0.provider == provider && $0.from == id }?.to ?? id
    }

    /// Ids the account had before `id`, as many as a payload may hold.
    func previous(_ provider: Provider, _ id: String) -> [String] {
        Array(moves.filter { $0.provider == provider && $0.to == id }.map(\.from).suffix(CompanionPayload.maxPreviousAccountIds))
    }

    mutating func retire(_ salt: Data, for new: Data, used ids: Set<String>) {
        // A salt may come back, so the new one is never a retired one.
        retiredSalts.removeAll { $0 == salt || $0 == new }
        retiredSalts.append(salt)
        used.formUnion(ids)
        used.formUnion(issued)
        issued = []
    }

    /// The identity was observed: its current id, and where its earlier ones go.
    mutating func observe(_ identity: AccountIdentity, id: String) {
        issued.insert(id)
        guard let provider = identity.provider else { return }
        let old = retiredSalts.map { SubjectHasher(salt: $0).hash(identity.subject) }.filter { $0 != id && used.contains($0) }
        moves.removeAll { $0.provider == provider && $0.from == id }
        for i in moves.indices where moves[i].provider == provider && old.contains(moves[i].to) { moves[i].to = id }
        for from in old where !moves.contains(where: { $0.provider == provider && $0.from == from }) {
            moves.append(Move(provider: provider, from: from, to: id))
        }
    }
}
