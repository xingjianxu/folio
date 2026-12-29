import Foundation
import Testing
@testable import Folio

@MainActor
struct WindowSessionTests {
    @Test func roundTripRestoresBothLevelsAndIndependentPanes() throws {
        let workspace = WorkspaceState()
        let first = workspace.selectedTab
        first.isInspectorPresented = true
        workspace.createGroup(named: "Design", for: first.id)
        workspace.togglePin(first.id)
        first.layout.toggleSplit()
        first.layout.resize(to: 0.6, available: 800)
        let right = try #require(first.layout.right)
        let pinned = right.selectedTab
        right.togglePin(pinned.id)
        right.createGroup(named: "Design", for: pinned.id)
        pinned.browser.navigate(to: SampleDirectorySource.cover)
        let other = right.addTab()
        let browser = other.browser
        browser.navigate(to: SampleDirectorySource.projects)
        browser.navigate(to: SampleDirectorySource.album)
        browser.navigate(to: SampleDirectorySource.pages)
        #expect(browser.goBack())
        browser.select(["album-project"])
        browser.scrollAnchor = "album-project"
        browser.reverseSortOrder()
        browser.filterOptions = BrowserFilterOptions(syntax: .regex, caseSensitive: true,
                                                    multipleTerms: true, filterFolders: false)
        browser.updateFilter("project")
        let second = workspace.addTab()
        second.browser.navigate(to: SampleDirectorySource.empty)
        workspace.selectTab(first.id)

        let bytes = try JSONEncoder().encode(SavedWindow(workspace, spaceID: UUID()))
        let restored = try JSONDecoder().decode(SavedWindow.self, from: bytes).restore()
        try #require(restored.tabs.count == 2)
        #expect(restored.selectedTab === restored.tabs.first)
        #expect(restored.selectedTab.isPinned)
        #expect(restored.groups == workspace.groups)
        #expect(restored.selectedTab.isInspectorPresented)
        #expect(restored.selectedTab.layout.splitRatio == 0.6)
        #expect(restored.tabs.last?.browser.currentLocation == SampleDirectorySource.empty)
        let pane = restored.selectedTab.activePane
        try #require(pane.tabs.count == 2)
        #expect(pane.groups == right.groups)
        #expect(pane.tabs.first?.isPinned == true)
        #expect(pane.tabs.first?.browser.currentLocation == SampleDirectorySource.cover)
        #expect(pane.browser.currentLocation == SampleDirectorySource.album)
        #expect(!pane.browser.isAscending)
        #expect(pane.browser.filterOptions == browser.filterOptions)
        #expect(pane.browser.filterQuery == "project")
        #expect(pane.browser.scrollAnchor == "album-project")
        pane.browser.updateFilter("")
        #expect(pane.browser.selectedIDs == ["album-project"])
        #expect(pane.browser.goForward())
        #expect(pane.browser.currentLocation == SampleDirectorySource.pages)
        #expect(pane.browser.goBack())
        #expect(pane.browser.currentLocation == SampleDirectorySource.album)
    }

    @Test func separateWindowsReopenOnceAndClosedWindowStaysClosed() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let first = UUID(), second = UUID()
        let store = try WindowSessionStore(url: url)
        let original = store.open(first, multiple: true) { _ in Issue.record("unexpected window") }
        original.workspace.addTab().browser.navigate(to: SampleDirectorySource.album)
        let another = store.open(second, multiple: true) { _ in Issue.record("unexpected window") }
        another.workspace.selectedTab.browser.navigate(to: SampleDirectorySource.cover)
        store.terminate()
        let next = try WindowSessionStore(url: url)
        var reopened: [UUID] = []
        let session = next.open(second, multiple: true) { reopened.append($0) }
        #expect(reopened == [first])
        #expect(session.workspace.selectedTab.browser.currentLocation == SampleDirectorySource.cover)
        let other = next.open(first, multiple: true) { reopened.append($0) }
        #expect(reopened == [first])
        #expect(other.workspace.tabs.count == 2)
        #expect(other.workspace.selectedTab.browser.currentLocation == SampleDirectorySource.album)
        next.close(second)
        next.close(first)
        let freshID = try WindowSessionStore(url: url).open(UUID(), multiple: false) { _ in
            Issue.record("single window mode")
        }
        #expect(freshID.workspace.tabs.count == 2)
    }

    @Test func unsupportedOrCorruptDocumentIsNotOverwritten() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for raw in [#"{"version":99,"windows":[]}"#, "broken"] {
            let bytes = Data(raw.utf8)
            try bytes.write(to: url)
            #expect(throws: (any Error).self) { try WindowSessionStore(url: url) }
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    private final class Client: DirectoryClient {
        var queries: [DirectoryQuery] = []
        var result: BrowserDirectory
        init(_ result: BrowserDirectory) { self.result = result }
        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            queries.append(query)
            return result
        }
    }

    @Test func sessionChecksIdentityAndNeverUsesSavedRowsOrPendingActions() async throws {
        var resource = FolioResource()
        resource.id.source.instanceID = "instance"
        resource.id.source.sourceID = "local"
        resource.id.objectID = "original"
        resource.address.local.path = Data([47, 0xff, 47, 65])
        resource.address.local.kind = .directory
        let location = BrowserLocation(try SavedResource(resource).location)
        let row = BrowserItem(id: "entry", name: "NeverCacheMe.txt", kind: .file)
        let client = Client(BrowserDirectory(location: location, name: "A", items: [row], resource: resource))
        let browser = BrowserState(client: client)
        await browser.loadPending()
        browser.select(["entry"])
        browser.scrollAnchor = "entry"
        browser.isOpening = true
        browser.updateFilter("foo")
        await browser.loadPending()
        let bytes = try JSONEncoder().encode(try #require(browser.savedBrowser))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("NeverCacheMe"))
        let saved = try JSONDecoder().decode(SavedBrowser.self, from: bytes)
        let reopened = BrowserState(client: client)
        reopened.restore(saved)
        #expect(reopened.savedBrowser?.location == location)
        #expect(reopened.directory == nil)
        #expect(!reopened.isOpening)
        #expect(reopened.selectedIDs.isEmpty)
        client.result.resource?.id.objectID = "replacement"
        await reopened.loadPending()
        #expect(client.queries.last?.location == location)
        #expect(client.queries.last?.text == "foo")
        #expect(reopened.directory == nil)
        #expect(reopened.canReturnToStart)
        #expect(reopened.visibleItems.isEmpty)
        reopened.returnToStart()
        await reopened.loadPending()
        #expect(client.queries.last?.location == nil)
        #expect(client.queries.last?.text == "")
        #expect(reopened.currentLocation == location)
        #expect(reopened.selectedIDs.isEmpty)
        #expect(!reopened.canReturnToStart)
    }

    @Test func persistedJobOnlyContainsLookupIdentity() throws {
        var summary = FolioJobSummary()
        summary.instanceID = "instance"
        summary.jobID = "job"
        summary.requestID = "request"
        summary.kind = .permanentDelete
        summary.state = .waiting
        summary.revision = 123
        let saved = SavedWindow(WorkspaceState(), spaceID: UUID(), jobs: [SavedJob(summary)])
        let bytes = try JSONEncoder().encode(saved)
        let reference = try #require(JSONDecoder().decode(SavedWindow.self, from: bytes).jobs.first?.reference)
        #expect(ActionRequestID(reference) == ActionRequestID(summary))
        #expect(reference.jobID == summary.jobID)
        #expect(reference.revision == 0)
        #expect(reference.state == .unspecified)
    }
}
