import Foundation
import Testing
@testable import PaceLeftKit

@Suite("Chart style preference")
struct ChartStyleTests {
    @Test func defaultsToRingAndRoundTrips() throws {
        let suite = "paceleft-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ChartStyle.load(from: defaults) == .ring)
        ChartStyle.bar.save(to: defaults)
        #expect(ChartStyle.load(from: defaults) == .bar)
        defaults.set("pie", forKey: ChartStyle.defaultsKey)
        #expect(ChartStyle.load(from: defaults) == .ring)
        #expect(ChartStyle.load(from: nil) == .ring)
    }
}
