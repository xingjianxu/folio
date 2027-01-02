import Foundation
import Testing
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct BrowserOutlineTests {
    private func settle(_ browser: BrowserState) async {
        while let task = browser.outline.branches.values.compactMap(\.reader).first {
            await task.value
        }
        await browser.outline.update?.value
    }

    @Test(arguments: BrowserSelectionMode.allCases)
    func nestedSelectionSurvivesSiblingCollapse(mode: BrowserSelectionMode) async throws {
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.projects)
        let album = try #require(browser.visibleItems.first { $0.kind == .directory })
        browser.selectionMode = mode
        browser.setExpanded(true, item: album, recursive: true)
        await settle(browser)
        let cover = try #require(browser.visibleItems.first { $0.id == "folder-cover" })
        let pages = try #require(browser.visibleItems.first { $0.id == "folder-pages" })
        #expect(browser.outlineCount == 8)
        #expect(browser.outlineDepth(of: "cover-draft") == 2)
        #expect(browser.outlineParent(of: "cover-draft")?.id == cover.id)
        #expect(browser.outlineIndex(of: "cover-draft") == browser.outlineIndex(of: cover.id).map { $0 + 1 })
        #expect(browser.currentLocation == SampleDirectorySource.projects)
        #expect(!browser.canGoBack)
        browser.select(["cover-draft", "pages-draft"], focus: "cover-draft")
        browser.setExpanded(false, item: cover)
        #expect(browser.selectedIDs == ["pages-draft"])
        #expect(browser.selectedItems.map(\.id) == ["pages-draft"])
        #expect(browser.isExpanded(pages))
        #expect(!browser.outlineSelectionStale)
        browser.setExpanded(true, item: cover)
        await settle(browser)
        #expect(browser.selectedIDs == ["pages-draft"])
        browser.useSelectionTool(.all)
        #expect(browser.selectedCount == 8)
        browser.select(browser.selectedIDs.subtracting([album.id]))
        #expect(browser.selectedCount == 7)
        browser.setExpanded(false, item: album, recursive: true)
        #expect(!browser.outlineActive)
        #expect(browser.selectedIDs == ["project-notes"])
        browser.setExpanded(true, item: album)
        await settle(browser)
        #expect(!browser.isExpanded(cover) && !browser.isExpanded(pages))
        browser.viewKind = .grid
        #expect(!browser.outlineEnabled && !browser.outlineActive)
        #expect(browser.visibleItems.count == 2)
    }

    @Test(arguments: [false, true])
    func ordinaryCollapseRestoresOnlyExpandedBranches(clearWhileClosed: Bool) async throws {
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.projects)
        let album = try #require(browser.visibleItems.first { $0.kind == .directory })
        browser.setExpanded(true, item: album)
        await settle(browser)
        let cover = try #require(browser.visibleItems.first { $0.id == "folder-cover" })
        let pages = try #require(browser.visibleItems.first { $0.id == "folder-pages" })
        browser.setExpanded(true, item: cover)
        await settle(browser)
        browser.select(["cover-draft", "project-notes"])
        browser.setExpanded(false, item: album)
        #expect(browser.outline.branches.isEmpty && browser.outline.rows.listings.isEmpty)
        #expect(browser.selectedIDs == ["project-notes"])
        browser.setExpanded(true, item: album)
        await settle(browser)
        #expect(browser.isExpanded(cover) && !browser.isExpanded(pages))
        #expect(browser.outlineIndex(of: "cover-draft") != nil)
        #expect(browser.selectedIDs == ["project-notes"])
        if clearWhileClosed { browser.setExpanded(false, item: album) }
        browser.setExpanded(false, item: album, recursive: true)
        browser.setExpanded(true, item: album)
        await settle(browser)
        #expect(!browser.isExpanded(cover) && !browser.isExpanded(pages))
        #expect(browser.outlineCount == 6)
    }

    @Test func expandedDirectoryEventsUpdateHiddenFileAssociation() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            let context = try #require(browser.localFiles?.context)
            let folder = try #require(browser.visibleItems.first { $0.name == "subfolder" })
            let child = root.appending(path: "subfolder")
            let oldURL = child.appending(path: ".old")
            let newURL = child.appending(path: ".new")
            try Data("tracked".utf8).write(to: oldURL)
            let resource = try LocalFiles.resource(at: oldURL, source: context.source)
            let id = try await context.information.change { @Sendable state in state.identify(resource) }
            browser.setExpanded(true, item: folder)
            defer { browser.setExpanded(false, item: folder) }
            await settle(browser)
            try #require(browser.outline.branches[folder.id]?.observer != nil)

            try FileManager.default.moveItem(at: oldURL, to: newURL)
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if await context.information.catalog.files[id]?.resource.displayName == ".new" { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(await context.information.catalog.files[id]?.resource.address.local.path == LocalFiles.path(of: newURL))
        }
    }

    private final class Client: DirectoryClient {
        var directories: [BrowserLocation: [BrowserItem]] = [:]
        var reads: [BrowserLocation] = []
        var hold: BrowserLocation?
        var started: CheckedContinuation<Void, Never>?

        func folder(_ path: String) -> BrowserItem {
            var resource = FolioResource()
            resource.id.source.instanceID = "fixture"
            resource.id.source.sourceID = "local"
            resource.id.objectID = path
            resource.address.local.path = Data(path.utf8)
            resource.address.local.kind = .directory
            resource.capabilities.list = true
            return BrowserItem(id: path, name: (path as NSString).lastPathComponent,
                               kind: .directory, resource: resource)
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            let location = try #require(query.location ?? folder("/root").destination)
            let path = String(decoding: try #require(location.fileLocation?.address.local.path), as: UTF8.self)
            reads.append(location)
            if location == hold {
                await withCheckedContinuation { started = $0 }
            }
            guard let items = directories[location] else { throw DirectoryFailure(.accessDenied) }
            return BrowserDirectory(location: location, name: path, items: items, resource: folder(path).resource)
        }
    }

    @Test func reopenSkipsReplacementsAndForgetsBranchesAfterNavigation() async throws {
        let client = Client()
        let root = try #require(client.folder("/root").destination)
        let folder = client.folder("/root/folder")
        let kept = client.folder("/root/folder/kept")
        let replaced = client.folder("/root/folder/replaced")
        let nested = client.folder("/root/folder/kept/nested")
        let location = try #require(folder.destination)
        let child = try #require(kept.destination)
        let grandchild = try #require(nested.destination)
        let original = try #require(replaced.destination)
        client.directories[root] = [folder]
        client.directories[location] = [kept, replaced]
        client.directories[child] = [nested]
        client.directories[original] = []
        client.directories[grandchild] = []
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.setExpanded(true, item: folder, recursive: true)
        await settle(browser)
        browser.setExpanded(false, item: folder)
        let replacement = BrowserItem(id: "new-id", name: replaced.name, kind: .directory, resource: replaced.resource)
        client.directories[location] = [replacement, kept, client.folder("/root/folder/new")]
        client.reads = []
        browser.setExpanded(true, item: folder)
        await settle(browser)
        #expect(client.reads == [location, child, grandchild])
        #expect(browser.isExpanded(kept) && browser.isExpanded(nested))
        #expect(!browser.isExpanded(replacement))
        browser.setExpanded(false, item: folder)
        #expect(browser.navigate(to: child))
        await browser.loadPending()
        #expect(browser.navigate(to: root))
        await browser.loadPending()
        browser.setExpanded(true, item: folder)
        await settle(browser)
        #expect(!browser.isExpanded(kept))
    }

    @Test(arguments: [false, true])
    func allFreezesAtKeyDownAndStopDropsLateChildren(stop: Bool) async throws {
        let client = Client()
        let root = try #require(client.folder("/root").destination)
        let folder = client.folder("/root/folder")
        let inside = client.folder("/root/folder/inside")
        let location = try #require(folder.destination)
        let delayed = try #require(inside.destination)
        client.directories[root] = [folder]
        client.directories[location] = [inside] + (1..<99).map { BrowserItem(id: "x\($0)", name: "x\($0)", kind: .file) }
        client.directories[delayed] = (0..<200).map { BrowserItem(id: "y\($0)", name: "y\($0)", kind: .file) }
        client.hold = delayed
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.setExpanded(true, item: folder, recursive: true)
        while client.started == nil { await Task.yield() }
        await browser.outline.update?.value
        let reading = try #require(browser.outline.branches[inside.id]?.reader)
        #expect(browser.outlineProgress == 1)
        #expect(browser.outlineCount == 100)
        browser.useSelectionTool(.all)
        #expect(browser.selectedCount == 100)
        if stop { browser.stopExpanding() }
        client.started?.resume()
        await reading.value
        #expect(browser.outlineProgress == nil)
        #expect(browser.selectedCount == 100)
        #expect(browser.outlineCount == (stop ? 100 : 300))
        #expect(browser.isExpanded(inside) == !stop)
        browser.useSelectionTool(.all)
        #expect(browser.selectedCount == (stop ? 100 : 300))
    }

    @Test func changedChildDropsStaleSelectionInsteadOfAdoptingSameName() async throws {
        let client = Client()
        let folder = client.folder("/root/folder")
        let location = try #require(folder.destination)
        let denied = client.folder("/root/denied")
        client.directories[try #require(client.folder("/root").destination)] = [folder, denied]
        client.directories[location] = [BrowserItem(id: "old", name: "same", kind: .file)]
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.setExpanded(true, item: folder)
        browser.setExpanded(true, item: denied)
        await settle(browser)
        #expect(browser.outlineError(denied) != nil)
        browser.select(["old", denied.id])
        client.directories[location] = [BrowserItem(id: "new", name: "same", kind: .file)]
        browser.refreshOutlineDirectory(location)
        await settle(browser)
        #expect(browser.outlineSelectionStale)
        #expect(browser.selectedIDs == [denied.id])
        #expect(browser.outlineIndex(of: "old") == nil)
        browser.select(["new"])
        #expect(!browser.outlineSelectionStale)
        #expect(browser.parentDirectory(of: try #require(browser.selectedItems.first))?.id == folder.resource?.id)
    }

    @Test(arguments: [false, true])
    func removingExpandedFolderInvalidatesWholeSelection(keepSibling: Bool) async throws {
        let client = Client()
        let root = try #require(client.folder("/root").destination)
        let folder = client.folder("/root/folder")
        let other = client.folder("/root/other")
        client.directories[root] = [folder, other]
        client.directories[try #require(folder.destination)] = [BrowserItem(id: "child", name: "file", kind: .file)]
        client.directories[try #require(other.destination)] = []
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.setExpanded(true, item: folder)
        if keepSibling { browser.setExpanded(true, item: other) }
        await settle(browser)
        browser.select(["child", other.id])
        client.directories[root] = [other]
        browser.retryLoad()
        await browser.loadPending()
        await settle(browser)
        #expect(browser.outlineActive == keepSibling)
        #expect(browser.outlineSelectionStale)
        #expect(browser.selectedIDs == [other.id])
        #expect(browser.outlineIndex(of: "child") == nil)
        if keepSibling { browser.setExpanded(false, item: other) }
        #expect(browser.outlineSelectionStale)
        browser.select([other.id])
        #expect(!browser.outlineSelectionStale)
    }

    @Test func strokeDoesNotSelectNewChildrenReplacingItsAnchor() async throws {
        let client = Client()
        let folder = client.folder("/root/folder")
        let other = client.folder("/root/other")
        client.directories[try #require(client.folder("/root").destination)] = [folder, other]
        client.directories[try #require(folder.destination)] = [
            BrowserItem(id: "first", name: "first", kind: .file),
            BrowserItem(id: "second", name: "second", kind: .file)
        ]
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.selectionMode = .professional
        browser.setExpanded(true, item: folder)
        var stroke = try #require(SelectionStroke(browser: browser, row: 1))
        #expect(browser.focusedID == other.id)
        await settle(browser)
        #expect(browser.item(at: 1)?.id == "first")
        stroke.extend(to: 2, in: browser)
        #expect(browser.selectedIDs.isEmpty)
        #expect(browser.focusedID == other.id)
    }

    @Test func twoPagedBranchesSelectUncachedRowsByOwner() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let a = folder.appending(path: "subfolder")
            let b = folder.appending(path: "second")
            try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
            for parent in [a, b] {
                for i in 0..<769 { try Data().write(to: parent.appending(path: "\(i).txt")) }
            }
            browser.retryLoad()
            await browser.loadPending()
            let parents = browser.visibleItems
            try #require(parents.count == 2)
            for parent in parents { browser.setExpanded(true, item: parent) }
            await settle(browser)
            #expect(browser.outlineCount == 1540)
            #expect(browser.visibleItems.count < 1540)
            #expect(browser.item(at: 769) == nil)
            // Filling the next page keeps the anchor at its original position.
            let gap = try #require(browser.outline.rows.gaps.first?.range.lowerBound)
            browser.selectionMode = .professional
            var stroke = try #require(SelectionStroke(browser: browser, row: gap - 1))
            browser.showRows((gap - 1)..<(gap + 1))
            await browser.outline.pageTask?.value
            stroke.extend(to: gap, in: browser)
            #expect(browser.selectedPositions == Set([gap - 1, gap]))
            browser.select([])
            browser.selectionMode = .standard
            let localFiles = try #require(browser.localFiles)
            // Push both versions out of the normal localFiles cache, without
            // changing the actual directories or their event cursors.
            for _ in 0..<17 {
                _ = try await localFiles.list(DirectoryQuery(location: browser.currentLocation, ascending: true,
                                                         text: "", locate: false))
            }
            browser.showRows(765..<775)
            await browser.outline.pageTask?.value
            let lead = try #require(browser.item(at: 769))
            #expect(browser.parentDirectory(of: lead)?.id == parents.first?.resource?.id)
            #expect(browser.item(at: 770)?.id == parents.last?.id)
            browser.useSelectionTool(.all)
            await browser.prefetch()
            #expect(browser.selectedCount == 1540)
            browser.select(browser.selectedIDs.subtracting(parents.map(\.id)))
            #expect(browser.selectedCount == 1538)
            #expect(browser.selectedItems.count == 1538)
            #expect(browser.selectedPositions.count == 1538)
            browser.retryLoad()
            await browser.loadPending()
            await settle(browser)
            #expect(!browser.outlineSelectionStale)
            #expect(browser.selectedPositions.count == 1538)
            for parent in parents {
                let entries = browser.selectedItems.filter { browser.parentDirectory(of: $0)?.id == parent.resource?.id }
                #expect(entries.count == 769)
                #expect(Set(entries.map(\.name)).count == 769)
            }
            browser.setExpanded(false, item: parents[0])
            #expect(browser.selectedCount == 769)
            #expect(browser.outlineCount == 771)
            #expect(browser.selectedPositions == Set(2..<771))
            browser.setExpanded(false, item: parents[1])
            #expect(browser.selectedCount == 0)
        }
    }

    @Test func reopeningPagedBranchLoadsOnlyRememberedChildAndReleasesWatches() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let parent = try #require(browser.visibleItems.first)
            let directory = folder.appending(path: "subfolder")
            for index in 0...DirectoryWindow.size {
                try FileManager.default.createDirectory(at: directory.appending(path: "group-\(index)"),
                                                        withIntermediateDirectories: false)
            }
            browser.setExpanded(true, item: parent)
            await settle(browser)
            let last = browser.outlineCount - 1
            #expect(browser.item(at: last) == nil)
            browser.showRows(last..<(last + 1))
            await browser.outline.pageTask?.value
            let child = try #require(browser.item(at: last))
            browser.setExpanded(true, item: child)
            await settle(browser)
            let observers = browser.outline.branches.values.compactMap(\.observer)
            #expect(observers.count == 2)
            browser.setExpanded(false, item: parent)
            #expect(browser.outline.watched.isEmpty)
            #expect(observers.allSatisfy { $0.isCancelled })
            browser.setExpanded(true, item: parent)
            await settle(browser)
            #expect(browser.outline.expanded == [parent.id, child.id])
            #expect(browser.item(at: last)?.id == child.id)
            browser.setExpanded(false, item: parent, recursive: true)
            browser.setExpanded(true, item: parent)
            await settle(browser)
            #expect(browser.outline.expanded == [parent.id])
            #expect(browser.item(at: last) == nil)
        }
    }

    @Test func pagedRootRetainsItsOffscreenSelectionOnRefresh() async throws {
        try await LocalBrowserFixture.withBrowser(files: (0..<769).map { "z\($0).txt" }) { browser, root in
            let folder = try #require(browser.item(at: 0))
            for (name, access) in [("A.txt", 1_701_000_000), ("Z.txt", 1_702_000_000)] {
                let url = root.appending(path: "subfolder").appending(path: name)
                try Data().write(to: url)
                let times = [timeval(tv_sec: access, tv_usec: 0), timeval(tv_sec: access, tv_usec: 0)]
                try #require(utimes(url.path, times) == 0)
            }
            browser.setExpanded(true, item: folder)
            await settle(browser)
            #expect(!browser.canSortAndGroupLocally)
            #expect(browser.item(at: 1)?.name == "A.txt")
            #expect(browser.item(at: 2)?.name == "Z.txt")
            let lastRow = browser.outlineCount - 1
            browser.showRows(lastRow..<(lastRow + 1))
            await browser.outline.pageTask?.value
            let file = try #require(browser.item(at: lastRow))
            browser.select([file.id, folder.id])
            browser.retryLoad()
            await browser.loadPending()
            await settle(browser)
            #expect(browser.isExpanded(folder))
            #expect(!browser.outlineSelectionStale)
            #expect(browser.selectedIDs == [file.id, folder.id])
            #expect(browser.selectedPositions == Set([0, lastRow]))
        }
    }

    @Test func scrollingReassignsBoundedWatchesAndNavigationRetiresThem() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let root = try #require(browser.visibleItems.first)
            for index in 0..<18 {
                let dir = folder.appending(path: "subfolder/child-\(index)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                try Data().write(to: dir.appending(path: "child.txt"))
            }
            browser.setExpanded(true, item: root, recursive: true)
            await settle(browser)
            #expect(browser.outlineCount == 37)
            #expect(browser.outline.watched.count == BrowserOutlineState.observerLimit)
            let unwatched = try #require(browser.outline.branches.values.first { $0.observer == nil })
            let row = try #require(browser.outlineIndex(of: unwatched.item.id))
            browser.showRows(row..<(row + 2))
            #expect(browser.outline.watched.contains(unwatched.item.id))
            #expect(browser.outline.watched.count == BrowserOutlineState.observerLimit)
            let observers = browser.outline.branches.values.compactMap(\.observer)
            let next = try #require(root.destination)
            #expect(browser.navigate(to: next))
            await browser.loadPending()
            #expect(browser.currentLocation == next)
            #expect(!browser.outlineActive)
            #expect(browser.outline.watched.isEmpty)
            #expect(observers.allSatisfy { $0.isCancelled })
            #expect(browser.visibleItems.count == 18)
        }
    }

    @Test func filterSortAndSeparateTabsRetainOnlyCorrectRows() async throws {
        let first = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.projects)
        let second = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.projects)
        let album = try #require(first.visibleItems.first { $0.kind == .directory })
        first.setExpanded(true, item: album)
        await settle(first)
        first.select(["album-project"])
        first.reverseSortOrder()
        #expect(first.selectedItems.map(\.id) == ["album-project"])
        let position = try #require(first.outlineIndex(of: "album-project"))
        #expect(first.item(at: position)?.id == "album-project")
        #expect(second.outlineCount == 2)
        #expect(!second.outlineActive && second.selectedIDs.isEmpty)
        first.updateFilter("画册")
        #expect(first.outlineCount == 1)
        #expect(first.selectedIDs.isEmpty)
        first.updateFilter("")
        #expect(first.outlineCount == 6)
        #expect(first.selectedItems.map(\.id) == ["album-project"])
        #expect(!second.outlineActive)
    }
}
