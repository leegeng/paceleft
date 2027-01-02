import Foundation

public enum JSONCoding {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .custom { date, encoder in
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var c = encoder.singleValueContainer()
            try c.encode(f.string(from: date))
        }
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = TimestampParser.iso8601(s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "invalid date")
            }
            return date
        }
        return d
    }
}

public enum SnapshotCacheError: Error, Equatable, Sendable {
    case unsupportedSchema(Int)
}

/// Latest-state cache shared by the app, BG task and widget (`<AppGroup>/snapshot-v2.json`).
/// Not the canonical history: it can always be rebuilt from SwiftData.
public struct SnapshotCache: Sendable {
    public static let fileName = "snapshot-v2.json"
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent(Self.fileName)
    }

    /// App Group container cache. nil when the group is not provisioned.
    public static func appGroup(_ identifier: String) -> SnapshotCache? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier).map(SnapshotCache.init)
    }

    /// Reads the envelope. A corrupt file is moved aside (kept for diagnosis) and nil is returned.
    /// An unsupported schema is left untouched and reported so the UI can ask for an update.
    public func read() throws -> SnapshotEnvelope? {
        var result: Result<SnapshotEnvelope?, Error> = .success(nil)
        coordinate(writing: false) { url in
            result = Result { try self.readUncoordinated(url) }
        }
        return try result.get()
    }

    /// Merges states into the file atomically: read → merge → write, under file coordination.
    @discardableResult
    public func merge(_ states: [ProviderState], generatedAt: Date) throws -> SnapshotEnvelope {
        var result: Result<SnapshotEnvelope, Error> = .failure(CocoaError(.fileWriteUnknown))
        coordinate(writing: true) { url in
            result = Result {
                let existing: SnapshotEnvelope?
                do { existing = try self.readUncoordinated(url) }
                catch SnapshotCacheError.unsupportedSchema(let v) { throw SnapshotCacheError.unsupportedSchema(v) }
                let merged = SnapshotCache.merge(existing: existing, incoming: states, generatedAt: generatedAt)
                try self.writeUncoordinated(merged, to: url)
                return merged
            }
        }
        return try result.get()
    }

    /// Changes the file in place, if there is one and the change makes a difference.
    func update(generatedAt: Date, _ change: (SnapshotEnvelope) -> SnapshotEnvelope) throws {
        var failure: Error?
        coordinate(writing: true) { url in
            do {
                guard let envelope = try self.readUncoordinated(url) else { return }
                var changed = change(envelope)
                guard changed != envelope else { return }
                changed.generatedAt = max(envelope.generatedAt, generatedAt)
                try self.writeUncoordinated(changed, to: url)
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    /// Replaces the whole file (used when rebuilding from canonical history).
    public func replace(with envelope: SnapshotEnvelope) throws {
        var failure: Error?
        coordinate(writing: true) { url in
            do { try self.writeUncoordinated(envelope, to: url) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    /// Drops the states of removed connections (disconnect): the widget must not show them.
    public func remove(keys: Set<String>, generatedAt: Date) throws {
        guard !keys.isEmpty else { return }
        var failure: Error?
        coordinate(writing: true) { url in
            do {
                guard var envelope = try self.readUncoordinated(url) else { return }
                envelope.providers.removeAll { keys.contains($0.connectionKey) }
                envelope.generatedAt = max(envelope.generatedAt, generatedAt)
                try self.writeUncoordinated(envelope, to: url)
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
    }

    // MARK: Merge policy

    /// Per connection: the latest attempt wins for status/error/timing, but a snapshot is never replaced
    /// by an older one or dropped by a failure. Connections not in `incoming` are kept unchanged.
    static func merge(existing: SnapshotEnvelope?, incoming: [ProviderState], generatedAt: Date) -> SnapshotEnvelope {
        var byConnection: [String: ProviderState] = [:]
        for s in existing?.providers ?? [] { byConnection[s.connectionKey] = s }
        for new in incoming {
            guard let old = byConnection[new.connectionKey], old.accountId == new.accountId else {
                // New connection, or the account changed: never carry another account's values.
                byConnection[new.connectionKey] = new
                continue
            }
            let newerAttempt = (new.lastAttemptAt ?? .distantPast) >= (old.lastAttemptAt ?? .distantPast)
            var merged = newerAttempt ? new : old
            let oldSnap = old.snapshot, newSnap = new.snapshot
            switch (oldSnap, newSnap) {
            case let (o?, n?): merged.snapshot = n.fetchedAt >= o.fetchedAt ? n : o
            case let (o?, nil): merged.snapshot = o
            case let (nil, n): merged.snapshot = n
            }
            merged.lastSuccessAt = merged.snapshot?.fetchedAt
            byConnection[new.connectionKey] = merged
        }
        let providers = byConnection.values.sorted {
            $0.provider != $1.provider ? $0.provider < $1.provider : $0.connectionId < $1.connectionId
        }
        let newest = max(generatedAt, existing?.generatedAt ?? .distantPast)
        return SnapshotEnvelope(generatedAt: newest, providers: providers)
    }

    // MARK: File I/O

    private func readUncoordinated(_ url: URL) throws -> SnapshotEnvelope? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        struct Header: Decodable { let schemaVersion: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else {
            quarantine(url)
            return nil
        }
        guard header.schemaVersion == SnapshotEnvelope.currentSchemaVersion else {
            throw SnapshotCacheError.unsupportedSchema(header.schemaVersion)
        }
        guard let envelope = try? JSONCoding.decoder().decode(SnapshotEnvelope.self, from: data) else {
            quarantine(url)
            return nil
        }
        return envelope
    }

    private func writeUncoordinated(_ envelope: SnapshotEnvelope, to url: URL) throws {
        let data = try JSONCoding.encoder().encode(envelope)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }

    private func quarantine(_ url: URL) {
        let dest = url.deletingLastPathComponent()
            .appendingPathComponent("snapshot-v2.corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: dest)
    }

    private func coordinate(writing: Bool, _ body: (URL) -> Void) {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        if writing {
            coordinator.coordinate(writingItemAt: fileURL, options: .forMerging, error: &error, byAccessor: body)
        } else {
            coordinator.coordinate(readingItemAt: fileURL, options: [], error: &error, byAccessor: body)
        }
        if error != nil { body(fileURL) } // coordination unavailable: still perform the (atomic) operation
    }
}
