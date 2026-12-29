import Foundation
import Testing
@testable import Folio

@MainActor
struct MainWindowPolicyTests {
    @Test func singleWindowReusesOnlyTheRemainingBrowser() {
        let policy = MainWindowPolicy(defaults: nil)
        #expect(!policy.allowsMultiple)
        let first = policy.windowToOpen()
        policy.opened(first)
        policy.opened(first)
        #expect(policy.windowToOpen() == first)
        policy.setAllowsMultiple(true)
        let second = policy.windowToOpen()
        #expect(second != first)
        policy.opened(second)
        #expect(!policy.canChangeMode)
        policy.setAllowsMultiple(false)
        #expect(policy.allowsMultiple)
        policy.closed(first)
        policy.setAllowsMultiple(false)
        #expect(!policy.allowsMultiple)
        #expect(policy.windowToOpen() == second)
        policy.closed(second)
        #expect(policy.windowToOpen() != second)
    }

    @Test func onlyThePreferencePersistsAcrossLaunches() throws {
        let suite = "FolioTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = MainWindowPolicy(defaults: defaults)
        first.setAllowsMultiple(true)
        first.opened(UUID())
        first.opened(UUID())
        let next = MainWindowPolicy(defaults: defaults)
        #expect(next.allowsMultiple)
        #expect(next.canChangeMode)
        next.setAllowsMultiple(false)
        #expect(!MainWindowPolicy(defaults: defaults).allowsMultiple)
    }
}
