import Foundation
import Testing
@testable import Folio

@MainActor
struct MenuBarActionTests {
    @Test func customOrderRejectsDuplicatesRestoresNewItemsAndPreservesHiddenEntries() {
        var layout = MenuBarLayout(order: ["recent", "recent", "favorites", "other", "shelf"],
                                   hidden: ["search", "favorites", "other", "inbox"])
        #expect(layout.order.prefix(2) == [.recent, .shelf])
        #expect(layout.order.count == MenuBarSection.allCases.count)
        #expect(!layout.order.map(\.id).contains("search"))
        #expect(!layout.order.map(\.id).contains("favorites"))
        #expect(layout.hidden == [.inbox])
        layout.move(.recent, by: -1)
        layout.move(.shelf, by: -1)
        let restored = MenuBarLayout(order: layout.order.map(\.id), hidden: layout.hidden.map(\.id))
        #expect(restored.visible.first == .shelf)
        #expect(restored.visible == layout.visible)
    }

    @Test func menuUsesTheActiveWindowAndDeliversExactlyOnce() throws {
        let policy = MainWindowPolicy(defaults: nil)
        let window = policy.windowToOpen()
        policy.opened(window)
        policy.route(.recent)
        #expect(policy.menuWindowRequest == window)
        #expect(policy.takeRequest(in: UUID()) == nil)
        #expect(policy.takeRequest(in: window) == .recent)
        #expect(policy.takeRequest(in: window) == nil)
        policy.closed(window)
        policy.route(.shelf)
        let fresh = try #require(policy.menuWindowRequest)
        policy.openFromMenuIfNeeded()
        #expect(fresh != window)
        #expect(policy.menuWindowRequest == fresh)
        policy.opened(fresh)
        policy.setAllowsMultiple(true)
        policy.opened(window)
        policy.activeWindow = window
        policy.route(.jobs)
        #expect(policy.takeRequest(in: window) == .jobs)
    }

    @Test func recentDirectoriesPreserveOriginalBytesAndRemoveDuplicates() {
        func place(_ suffix: UInt8, source: String = "here") -> BrowserLocation {
            var location = FolioLocation()
            location.source.instanceID = source
            location.source.sourceID = "local"
            location.address.local.path = Data([47, suffix])
            location.address.local.kind = .directory
            return BrowserLocation(location)
        }
        let browser = SavedBrowser(
            location: place(65), reference: nil,
            back: [place(66), place(65), place(66), place(255)], forward: [place(67), place(68, source: "away")],
            ascending: true, showsHidden: false, anchor: nil,
            selection: SavedSelection(ids: [], row: 0, hints: []), beforeFilter: nil, filter: "", quickFind: false,
            syntax: 0, caseSensitive: false, multipleTerms: false, filterFolders: false
        )
        #expect(browser.recentDirectories == [place(255), place(66), place(67)])
    }

    @Test func samplesOnlyRunningTransfersAndRejectsForeignOrUnorderedResults() throws {
        var summary = FolioJobSummary()
        summary.jobID = "job"
        summary.requestID = "request"
        summary.instanceID = "current"
        summary.kind = .copy
        summary.state = .running
        summary.bytesTotal = 900
        summary.bytesDone = 200
        var queue = FolioQueueSnapshot()
        queue.instanceID = "current"
        queue.entries = [.with { $0.jobID = "job"; $0.phase = .executing }]
        var page = FolioMessagePage()
        page.unreadCount = 102
        page.messages = [.with { $0.id = 10; $0.job = summary; $0.category = .conflict }]
        func read(_ previous: MenuBarSnapshot? = nil) throws -> MenuBarSnapshot {
            try MenuBarSnapshot(instance: "current", jobs: [summary], queue: queue, page: page, previous: previous)
        }
        let first = try read()
        #expect(first.unread == 102)
        #expect(first.messages.first?.title == "复制遇到冲突")
        queue.entries[0].bytesDone = 200
        queue.entries[0].activeMicros = 500_000
        let second = try read(first)
        #expect(second.detail(summary) == "执行中 · 200 B / 900 B · 400 B/s")
        summary.state = .paused
        #expect(second.detail(summary) == "已暂停 · 200 B / 900 B")
        queue.entries[0].phase = .manual
        #expect(try read(second).rates.isEmpty)
        page.messages[0].job.instanceID = "foreign"
        #expect(throws: MenuBarSnapshot.Failure.self) { try read() }
        page.messages[0].job = summary
        page.messages += page.messages
        #expect(throws: MenuBarSnapshot.Failure.self) { try read() }
        page.messages = []
        queue.instanceID = "foreign"
        #expect(throws: MenuBarSnapshot.Failure.self) { try read() }
    }
}
