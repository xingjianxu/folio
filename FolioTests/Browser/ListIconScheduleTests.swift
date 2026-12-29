import Foundation
import Testing
@testable import Folio

@MainActor
struct ListIconScheduleTests {
    @Test func fastReversalDefersUntilSlowOrStationary() async throws {
        let icons = ListIconSchedule()
        icons.update(0..<18, now: 1)
        #expect(icons.eligible == 0..<18)
        icons.update(1..<19, now: 1.1)
        #expect(icons.eligible == 1..<19)
        icons.update(8..<26, now: 1.12)
        #expect(icons.eligible.isEmpty)
        icons.update(8..<27, now: 1.13)
        icons.update(4..<23, now: 1.14)
        #expect(icons.eligible.isEmpty)
        // Between the two speed thresholds, retain the fast classification.
        icons.update(3..<22, now: 1.152)
        #expect(icons.eligible.isEmpty)
        icons.update(2..<21, now: 1.19)
        #expect(icons.eligible == 2..<21)

        icons.update(980..<999, now: 10)
        icons.update(240..<259, now: 10.02)
        icons.update(240..<258, now: 10.04)
        #expect(icons.eligible.isEmpty)
        let deadline = ContinuousClock.now + .seconds(2)
        while icons.eligible.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(icons.eligible == 240..<258)
    }

    @Test func detachingCancelsLandingWithoutAffectingNeighbor() async throws {
        let left = ListIconSchedule()
        let right = ListIconSchedule()
        left.update(0..<12, now: 1)
        right.update(36..<52, now: 1)
        left.update(20..<32, now: 1.025)
        left.reset()
        try await Task.sleep(for: .milliseconds(180))
        #expect(left.eligible.isEmpty)
        #expect(right.eligible == 36..<52)
        left.update(120..<132, now: 1.03)
        #expect(left.eligible == 120..<132)
        left.update(0..<0, now: 1.04)
        #expect(left.eligible.isEmpty)
    }
}
