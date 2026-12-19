import Foundation

/// Widget-side use of Mac observations: when the widget reloads, values a Mac put in iCloud that
/// are newer than the app's cache are shown in place of the cached ones.
///
/// Display only. The result is never written back: the app stays the only writer of the cache and
/// history, and the next app refresh records the same observation once.
public enum CompanionOverlay {
    /// `payloads` is everything iCloud returned, or nil when iCloud couldn't be read (then nothing
    /// changes). A connection whose record is missing from a successful read is shown
    /// as stopped, with its last values, as the app will record it.
    public static func apply(_ payloads: [CompanionPayload]?, to envelope: SnapshotEnvelope,
                             connections: [Connection]) -> SnapshotEnvelope {
        let sources = Dictionary(connections.map { ($0.key, $0.source) },
                                 uniquingKeysWith: { a, _ in a })
        guard let payloads, !sources.isEmpty else { return envelope }
        var out = envelope
        for i in out.providers.indices {
            let state = out.providers[i]
            guard let source = sources[state.connectionKey] else { continue }
            guard let newest = payloads.filter({ $0.provider == state.provider && $0.source.isSameSource(as: source) })
                    .max(by: { $0.observedAt < $1.observedAt }) else {
                out.providers[i].status = .error
                out.providers[i].error = SafeError(code: .sourceStopped)
                continue
            }
            guard newest.observedAt > (state.snapshot?.fetchedAt ?? .distantPast) || isStopped(state) else { continue }
            let snapshot = newest.observedAt > (state.snapshot?.fetchedAt ?? .distantPast)
                ? newest.snapshot(accountId: state.accountId) : state.snapshot
            out.providers[i].snapshot = snapshot
            out.providers[i].status = .ok
            out.providers[i].error = nil
            out.providers[i].lastSuccessAt = snapshot?.fetchedAt
        }
        return out
    }

    private static func isStopped(_ state: ProviderState) -> Bool {
        state.status == .error && state.error?.code == .sourceStopped
    }
}
