import Foundation
import Testing
@testable import Folio

@MainActor
struct LiveBrowserTests {
    @Test func newAndRestoredLocationTabsKeepSidebarStartWhileLoading() async throws {
        let root = location("/start")
        let child = location("/start/subfolder")
        var reads = 0
        let client = Client { query in
            reads += 1
            return BrowserDirectory(location: query.location ?? root, name: "folder", items: [])
        }
        let pane = PaneState(browser: BrowserState(client: client))
        let first = pane.selectedTab
        let restored = pane.addTab()
        await first.browser.loadPending()
        first.browser.navigate(to: child)
        await first.browser.loadPending()
        #expect(restored.browser.initialLocation == root)
        #expect(restored.browser.currentLocation == nil)
        await restored.browser.loadPending()
        #expect(restored.browser.currentLocation == root)
        let added = pane.addTab()
        #expect(added.browser.initialLocation == root)
        #expect(added.browser.currentLocation == nil)
        #expect(added.browser.requestID != nil)
        pane.selectTab(first.id)
        #expect(pane.browser.currentLocation == child)
        pane.closeTab(first.id)
        #expect(pane.browser === restored.browser)
        #expect(pane.browser.initialLocation == root)
        #expect(pane.browser.currentLocation == root)
        #expect(reads == 3)
    }

    @Test func filePeekKeepsItsSnapshot() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, _ in
            let file = try #require(browser.item(at: 0))
            browser.select([file.id])
            let preview = try #require(Peek(browser)).open(in: browser)
            #expect(preview.requestID == nil)
            #expect(preview.focusedID == file.id)
        }
    }

    @Test func tabsShareContextAndRefreshIndependently() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, folder in
            let pane = PaneState(browser: browser)
            let first = pane.selectedTab
            let second = pane.addTab()
            await second.browser.loadPending()
            #expect(browser.localFiles?.context === second.browser.localFiles?.context)
            let listing = browser.listing
            try Data().write(to: folder.appending(path: "B.txt"))
            second.browser.retryLoad()
            await second.browser.loadPending()
            #expect(browser.listing === listing)
            pane.selectTab(first.id)
            browser.retryLoad()
            await browser.loadPending()
            #expect(browser.visibleItems.contains { $0.name == "B.txt" })
            #expect(browser.listing !== second.browser.listing)
            #expect(browser.requestID == nil)
        }
    }

    private final class Client: DirectoryClient {
        var load: (DirectoryQuery) async throws -> BrowserDirectory

        init(_ load: @escaping (DirectoryQuery) async throws -> BrowserDirectory) {
            self.load = load
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            try await load(query)
        }
    }

    private func location(_ path: String) -> BrowserLocation {
        var location = FolioLocation()
        location.source.instanceID = "fixture"
        location.source.sourceID = "local"
        location.address.local.kind = .directory
        location.address.local.path = Data(path.utf8)
        return BrowserLocation(location)
    }

    @Test(arguments: [false, true])
    func lateResponseCannotCommitAfterNavigation(failure: Bool) async {
        let root = location("/start")
        let slow = location("/slow")
        let latest = location("/new")
        let (started, signal) = AsyncStream<Void>.makeStream()
        var resume: CheckedContinuation<Void, Never>?
        let browser = BrowserState(client: Client { query in
            if query.location == slow {
                await withCheckedContinuation { continuation in
                    resume = continuation
                    signal.finish()
                }
                if failure { throw DirectoryFailure(.accessDenied) }
            }
            return BrowserDirectory(location: query.location ?? root, name: "fixture", items: [])
        })
        await browser.loadPending()
        browser.navigate(to: slow)
        let old = Task { await browser.loadPending() }
        for await _ in started {}
        browser.navigate(to: latest)
        await browser.loadPending()
        resume?.resume()
        await old.value
        #expect(browser.currentLocation == latest)
        #expect(browser.errorMessage == nil)
        #expect(browser.goBack())
        await browser.loadPending()
        #expect(browser.currentLocation == root)
        #expect(!browser.canGoBack)
    }

    @Test func initialFailureNeverFallsBackAndCanRetry() async {
        let client = Client { _ in throw DirectoryFailure(.accessDenied) }
        let browser = BrowserState(client: client)
        await browser.loadPending()
        #expect(browser.directory == nil)
        #expect(browser.errorMessage == LocalAccessMessage.localFiles)
        #expect(browser.visibleItems.isEmpty)
        let root = location("/retry")
        client.load = { _ in BrowserDirectory(location: root, name: "retry", items: []) }
        browser.retryLoad()
        await browser.loadPending()
        #expect(browser.errorMessage == nil)
        #expect(browser.currentLocation == root)
    }

    @Test func directoryOrderMatchesAndLocationAreAuthoritative() async {
        let root = location("/start")
        let first = BrowserItem(id: "1", name: "Z", kind: .file)
        let second = BrowserItem(id: "2", name: "A", kind: .file)
        let client = Client { _ in BrowserDirectory(location: root, name: "start", items: [first, second]) }
        let browser = BrowserState(client: client)
        await browser.loadPending()
        #expect(browser.visibleItems.map(\.id) == ["1", "2"])
        browser.select(["1"])
        client.load = { query in
            #expect(!query.ascending)
            #expect(query.text == "xyz")
            #expect(query.location == root)
            return BrowserDirectory(location: root, name: "start", items: query.locate ? [first, second] : [second],
                                    locatedID: "2")
        }
        browser.reverseSortOrder()
        browser.updateFilter("xyz")
        await browser.loadPending()
        #expect(browser.visibleItems.map(\.id) == ["2"])
        #expect(browser.selectedIDs.isEmpty)
        browser.toggleQuickFind()
        await browser.loadPending()
        #expect(browser.visibleItems.count == 2)
        #expect(browser.focusedID == "2")
        client.load = { _ in BrowserDirectory(location: root, name: "start", items: [first, second]) }
        browser.updateFilter("")
        await browser.loadPending()
        #expect(browser.selectedIDs == ["1"])
    }

    @Test func preservesPathBytesAndMapsHighlightAndPartialFailure() async throws {
        let base = location("/start")
        let bytes = Data([47, 0xFF, 47, 65])
        let target = try #require(base.replacingPath(bytes))
        let path = BreadcrumbPath(location: target)
        #expect(path.components.map(\.location).last == target)
        #expect(BreadcrumbPath.resolve(path.text, from: target) == target)
        #expect(BreadcrumbPath.resolve("relative", from: target) == nil)
        #expect(BreadcrumbPath.resolve("/start", from: target) == base)

        var page = FolioDirectoryPage()
        page.directory.id.source = try #require(base.fileLocation?.source)
        page.directory.address = try #require(base.fileLocation?.address)
        var entry = FolioDirectoryEntry()
        entry.resource.id.source = page.directory.id.source
        entry.resource.id.objectID = "real"
        entry.resource.address = try #require(target.fileLocation?.address)
        entry.resource.displayName = "文档📁"
        var span = FolioHighlight()
        span.start = 3
        span.end = 6
        entry.highlights = [span]
        var failure = FolioEntryFailure()
        failure.error = .accessDenied
        page.failures = [failure]
        page.entries = [entry]
        let directory = try await LocalDirectorySource.directory(page)
        let item = try #require(directory.items.first)
        #expect(item.destination == target)
        #expect(item.highlights.map { String(item.name[$0]) } == ["档"])
        #expect(directory.warning?.contains(LocalAccessMessage.localFiles) == true)
    }

    @Test func regexCorrectionKeepsSnapshotAndRestoresSelectionAndAnchor() async {
        let root = location("/start")
        let folder = BrowserItem(id: "folder", name: "Album", kind: .directory)
        let note = BrowserItem(id: "note", name: "Note", kind: .file)
        let hit = BrowserItem(id: "photo", name: "Photo", kind: .file, matched: true)
        let client = Client { query in
            if !query.text.isEmpty {
                let request = query.request(at: root.fileLocation!, offset: 0, limit: 1)
                #expect(request.query.caseSensitive)
                #expect(request.query.multipleTerms)
                #expect(request.query.skipFolders)
                #expect(request.query.syntax == .regex)
                #expect(request.query.text == query.text)
                #expect(request.query.mode == (query.locate ? .locate : .filter))
                if query.text == "[" { throw DirectoryFailure(.invalidPattern) }
            }
            let locate = query.locate && !query.text.isEmpty
            return BrowserDirectory(location: root, name: "start",
                                    items: query.text.isEmpty || locate ? [folder, note, hit] : [folder, hit],
                                    locatedID: locate ? hit.id : nil)
        }
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.select(["note"])
        browser.scrollAnchor = "note"
        browser.updateFilter("[")
        browser.filterOptions = BrowserFilterOptions(syntax: .regex, caseSensitive: true,
                                                     multipleTerms: true, filterFolders: false)
        await browser.loadPending()
        #expect(browser.filterError != nil)
        #expect(!SelectionTool.matches.isAvailable(in: browser))
        #expect(browser.failedLocation == nil)
        #expect(browser.errorMessage == nil)
        #expect(browser.visibleItems.map(\.id) == ["folder", "note", "photo"])
        #expect(browser.selectedIDs == ["note"])
        browser.updateFilter("^ $")
        await browser.loadPending()
        #expect(browser.filterError == nil)
        #expect(browser.visibleItems.map(\.id) == ["folder", "photo"])
        #expect(browser.selectedIDs.isEmpty)
        #expect(browser.matchCount == 1)
        browser.useSelectionTool(.matches)
        #expect(browser.selectedIDs == ["photo"])
        browser.toggleQuickFind()
        await browser.loadPending()
        #expect(browser.focusedID == "photo")
        #expect(browser.matchCount == 1)
        browser.updateFilter("")
        await browser.loadPending()
        #expect(browser.selectedIDs == ["note"])
        #expect(browser.scrollAnchor == "note")
    }

    @Test func visibilityFailureKeepsTheLastConsistentSnapshot() async {
        let root = location("/start")
        let visible = BrowserItem(id: "visible", name: "A", kind: .file)
        let hidden = BrowserItem(id: "hidden", name: ".B", kind: .file)
        let client = Client { query in
            #expect(query.excludeHidden)
            return BrowserDirectory(location: root, name: "start", items: [visible], hiddenCount: 1)
        }
        let state = BrowserState(client: client)
        await state.loadPending()
        client.load = { query in
            #expect(!query.excludeHidden)
            throw DirectoryFailure(.io)
        }
        state.toggleHiddenItems()
        await state.loadPending()
        #expect(state.errorMessage != nil)
        #expect(!state.showsHiddenItems)
        #expect(state.hiddenCount == 1)
        #expect(state.visibleItems.map(\.id) == ["visible"])
        client.load = { query in
            #expect(!query.excludeHidden)
            return BrowserDirectory(location: root, name: "start", items: [hidden, visible], hiddenCount: 1)
        }
        state.toggleHiddenItems()
        await state.loadPending()
        #expect(state.showsHiddenItems)
        #expect(BrowserSummary(browser: state).visibleCount == 2)
        #expect(!state.canGoBack)
    }
}
