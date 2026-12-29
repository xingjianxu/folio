import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserColumnTests {
    private final class Client: DirectoryClient {
        var read: (DirectoryQuery) async throws -> BrowserDirectory
        init(_ read: @escaping (DirectoryQuery) async throws -> BrowserDirectory) { self.read = read }
        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory { try await read(query) }
    }

    private func folder(_ path: String, list: Bool = true) -> BrowserItem {
        var resource = FolioResource()
        resource.id.source.instanceID = "fixture"
        resource.id.source.sourceID = "local"
        resource.id.objectID = path
        resource.address.local.path = Data(path.utf8)
        resource.address.local.kind = .directory
        resource.capabilities.list = list
        return BrowserItem(id: path, name: (path as NSString).lastPathComponent,
                           kind: .directory, resource: resource)
    }

    @Test(arguments: [false, true])
    func delayedDeepBranchCannotReplaceNewChildren(failure: Bool) async throws {
        let root = folder("/root"), a = folder("/root/A"), b = folder("/root/B")
        let middle = folder("/root/A/1"), slow = folder("/root/A/1/Same")
        let latest = folder("/root/B/Same")
        let (started, signal) = AsyncStream<Void>.makeStream()
        var resume: CheckedContinuation<Void, Never>?
        let browser = BrowserState(client: Client { query in
            let folder = [a, b, middle, slow].first { $0.destination == query.location } ?? root
            let items: [BrowserItem]
            switch folder.id {
            case a.id: items = [middle]
            case middle.id: items = [slow]
            case b.id: items = [latest]
            case slow.id:
                await withCheckedContinuation { continuation in
                    resume = continuation
                    signal.finish()
                }
                if failure { throw DirectoryFailure(.accessDenied) }
                items = [BrowserItem(id: "old", name: "old", kind: .file)]
            default: items = [a, b]
            }
            return BrowserDirectory(location: try #require(folder.destination), name: folder.name,
                                    items: items, resource: folder.resource)
        })
        await browser.loadPending()
        browser.viewKind = .columns
        browser.focusRow(a.id)
        var path = BrowserColumnPath()
        for next in [middle, slow] {
            path.update(browser, link: BrowserColumnLink(browser, items: browser.visibleItems))
            let child = try #require(path.child)
            await child.state.loadPending()
            path.choose(next, in: child, browser: browser)
            #expect(browser.selectedIDs == [next.id])
        }
        #expect(path.ancestors.count == 2)
        path.update(browser, link: BrowserColumnLink(browser, items: browser.visibleItems))
        let old = try #require(path.child)
        let loading = Task { await old.state.loadPending() }
        for await _ in started {}
        let first = try #require(path.ancestors.first)
        path.choose(b, in: first, browser: browser)
        #expect(path.ancestors.isEmpty && path.child == nil)
        #expect(browser.currentLocation == root.destination)
        #expect(browser.selectedIDs == [b.id])
        path.update(browser, link: BrowserColumnLink(browser, items: browser.visibleItems))
        let child = try #require(path.child)
        await child.state.loadPending()
        resume?.resume()
        await loading.value
        if let stale = old.state.visibleItems.first { path.choose(stale, in: old, browser: browser) }
        #expect(path.child?.state.visibleItems.map(\.id) == [latest.id])
        #expect(path.child?.state.errorMessage == nil)
        #expect(browser.selectedIDs == [b.id])
        path.choose(latest, in: child, browser: browser)
        #expect(browser.selectedIDs == [latest.id])
        #expect(browser.currentLocation == b.destination)
        #expect(browser.goBack())
        await browser.loadPending()
        #expect(browser.currentLocation == root.destination)
        #expect(browser.selectedIDs == [b.id])
    }

    @Test(arguments: BrowserSelectionMode.allCases)
    func namedViewKeepsSelectionAndRespectsFocusMode(mode: BrowserSelectionMode) throws {
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.projects)
        browser.selectionMode = mode
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        try views.saveAs("List")
        let list = try #require(views.active)
        browser.viewKind = .columns
        try views.saveAs("Columns")
        let columns = try #require(views.active)
        browser.select(["folder-album"], focus: "folder-album")
        try views.select(list.id)
        try views.select(columns.id)
        #expect(browser.viewKind == .columns)
        var path = BrowserColumnPath()
        path.update(browser, link: BrowserColumnLink(browser, items: browser.visibleItems))
        let album = try #require(path.child)
        let cover = try #require(album.state.visibleItems.first { $0.id == "folder-cover" })
        path.choose(cover, in: album, browser: browser)
        #expect(browser.currentLocation == SampleDirectorySource.album)
        #expect(browser.focusedID == cover.id)
        #expect(browser.selectedIDs == (mode == .standard ? [cover.id] : []))
        #expect(browser.namedViewID == nil)
        let parent = try #require(path.ancestors.first)
        let file = try #require(parent.state.visibleItems.first { $0.kind == .file })
        path.choose(file, in: parent, browser: browser)
        #expect(path.ancestors.isEmpty)
        #expect(browser.namedViewID == columns.id)
        #expect(browser.focusedID == file.id)
        #expect(BrowserColumnLink(browser, items: browser.visibleItems) == nil)
    }

    @Test func failedChildCanRetryAndHiddenOrUnlistableFoldersDoNotExpand() async throws {
        let root = folder("/root"), denied = folder("/root/Denied", list: false), a = folder("/root/A")
        let client = Client { query in
            guard query.location == nil else { throw DirectoryFailure(.accessDenied) }
            return BrowserDirectory(location: try #require(root.destination), name: "root",
                                    items: [a, denied], resource: root.resource)
        }
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.focusRow(denied.id)
        #expect(BrowserColumnLink(browser, items: browser.visibleItems) == nil)
        browser.focusRow(a.id)
        #expect(BrowserColumnLink(browser, items: [denied]) == nil)
        var path = BrowserColumnPath()
        path.update(browser, link: BrowserColumnLink(browser, items: browser.visibleItems))
        let child = try #require(path.child)
        await child.state.loadPending()
        #expect(child.state.errorMessage != nil)
        #expect(browser.errorMessage == nil)
        client.read = { query in
            BrowserDirectory(location: try #require(query.location), name: "A", items: [], resource: a.resource)
        }
        child.state.retryLoad()
        await child.state.loadPending()
        #expect(child.state.currentLocation == a.destination)
        #expect(child.state.visibleItems.isEmpty && child.state.errorMessage == nil)
        browser.select([a.id, denied.id], focus: a.id)
        path.update(browser, link: BrowserColumnLink(browser, items: browser.visibleItems))
        #expect(path.child == nil)
    }
}
