import Testing
@testable import PaceLeftKit

/// Runs a suite or test with a fixed UI language, so text expectations don't depend on the
/// language of the machine running the tests.
struct LanguageTrait: SuiteTrait, TestTrait, TestScoping {
    let language: AppLanguage
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        try await AppLanguage.$override.withValue(language) { try await function() }
    }
}

extension Trait where Self == LanguageTrait {
    static func language(_ language: AppLanguage) -> Self { LanguageTrait(language: language) }
}
