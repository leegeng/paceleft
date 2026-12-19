import Foundation
@testable import PaceLeftKit

/// Loads the sanitized CLI output samples from `<repo>/fixtures/providers`.
enum Fixtures {
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Fixtures.swift
        .deletingLastPathComponent() // Support
        .deletingLastPathComponent() // PaceLeftKitTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PaceLeftKit
        .deletingLastPathComponent() // ios
        .appendingPathComponent("fixtures/providers")

    static func data(_ provider: String, _ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("\(provider)/\(name).json"))
    }

    static func iso(_ s: String) -> Date { TimestampParser.iso8601(s)! }
}

extension Data {
    static func json(_ s: String) -> Data { Data(s.utf8) }
}
