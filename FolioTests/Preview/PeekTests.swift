import Foundation
import Testing
@testable import Folio

@MainActor
struct PeekTests {
    @Test func deepVisitRestoresParentAndInvalidatesCommands() throws {
        let workspace = WorkspaceState()
        let layout = workspace.selectedTab.layout
        let pane = layout.activePane
        let tab = pane.selectedTab
        let parent = tab.browser
        parent.navigate(to: SampleDirectorySource.projects)
        parent.select(["folder-album"])
        parent.scrollAnchor = "project-notes"
        let focus = parent.listFocusRequest
        let original = CommandContext(layout: layout, presentation: CommandPresentation())
        tab.beginPeek()
        let child = try #require(tab.peek)
        #expect(!original.acceptsCommands)
        #expect(child.currentLocation == SampleDirectorySource.album)
        #expect(child.selectedIDs.isEmpty && child.focusedID == nil)
        child.select(["folder-cover"])
        child.navigate(to: SampleDirectorySource.cover)
        child.select(["cover-draft"])
        let command = CommandContext(layout: layout, presentation: CommandPresentation())
        #expect(command.acceptsCommands)
        #expect(command.browser.selectedItems.map(\.id) == ["cover-draft"])
        #expect(SpringNavigation.shared.browser(in: pane) === child)
        #expect(pane.tabs.count == 1)

        let restored = SavedWindow(workspace, spaceID: UUID()).restore().selectedTab.activePane
        #expect(restored.browser.currentLocation == SampleDirectorySource.projects)
        #expect(restored.browser.selectedIDs == ["folder-album"])
        for includeTabs in [true, false] {
            let preset = try LayoutPreset(name: "With Peek", layout: layout, includesTabs: includeTabs,
                                          includesLocations: true)
            let copy = PaneLayout()
            preset.apply(to: copy)
            #expect(copy.activePane.browser.currentLocation == SampleDirectorySource.projects)
        }
        tab.closePeek()
        #expect(!command.acceptsCommands)
        #expect(pane.browser === parent)
        #expect(parent.selectedIDs == ["folder-album"])
        #expect(parent.focusedID == "folder-album")
        #expect(parent.scrollAnchor == "project-notes")
        #expect(parent.listFocusRequest != focus)
        #expect(parent.goBack())
        #expect(parent.currentLocation == SampleDirectorySource.root)
    }

    @Test func refusesAmbiguousSelectionAndPausesLinkedNavigation() throws {
        let pane = PaneState()
        let tab = pane.selectedTab
        let parent = pane.browser
        tab.beginPeek()
        #expect(tab.peek == nil)
        parent.select(["photo-2", "notes"])
        tab.beginPeek()
        #expect(tab.peek == nil)
        parent.select(["notes"])
        pane.link.join(PaneLinkGroup(name: "Pair", tint: .blue, source: pane.id), from: pane)
        let before = try #require(pane.linkEvent)
        tab.beginPeek()
        #expect(pane.linkEvent == nil)
        pane.browser.navigate(to: SampleDirectorySource.album)
        #expect(pane.linkEvent == nil)
        tab.closePeek()
        #expect(pane.linkEvent == before)
    }

    @Test(arguments: [BrowserSelectionMode.checkbox, .professional])
    func independentFocusDoesNotImportOtherSelections(mode: BrowserSelectionMode) throws {
        let pane = PaneState()
        pane.selectionMode = mode
        let tab = pane.selectedTab
        let parent = pane.browser
        parent.select(["report", "photo-2"], focus: "notes")
        tab.beginPeek()
        let child = try #require(tab.peek)
        #expect(child.viewKind == .gallery)
        #expect(child.focusedID == "notes")
        #expect(child.selectedIDs.isEmpty)
        child.select(["notes"])
        #expect(child.selectedItems.map(\.id) == ["notes"])
        tab.closePeek()
        #expect(parent.selectedIDs == ["report", "photo-2"])
        #expect(parent.focusedID == "notes")
        parent.select(["report", "notes"], focus: "notes")
        tab.beginPeek()
        #expect(tab.peek?.selectedIDs == ["notes"])
    }

    @Test(arguments: [PaneLayout.PeekDestination.tab, .pane])
    func promotionAdoptsExistingBrowserAndRetainsParent(destination: PaneLayout.PeekDestination) throws {
        let layout = PaneLayout()
        let pane = layout.activePane
        pane.selectionMode = .checkbox
        let tab = pane.selectedTab
        let parent = tab.browser
        parent.navigate(to: SampleDirectorySource.projects)
        parent.focusRow("folder-album")
        tab.beginPeek()
        let child = try #require(tab.peek)
        child.navigate(to: SampleDirectorySource.pages)
        child.select(["pages-draft"], focus: "pages-draft")
        child.scrollAnchor = "pages-draft"
        layout.promotePeek(in: pane, to: destination)
        #expect(tab.peek == nil && tab.browser === parent)
        #expect(layout.activePane.browser === child)
        #expect(layout.activePane.selectionMode == .checkbox)
        #expect(child.selectedIDs == ["pages-draft"] && child.scrollAnchor == "pages-draft")
        #expect(child.goBack())
        #expect(child.currentLocation == SampleDirectorySource.album)
        #expect(parent.currentLocation == SampleDirectorySource.projects)
        switch destination {
        case .tab: #expect(layout.panes.count == 1 && pane.tabs.count == 2)
        case .pane: #expect(layout.panes.count == 2 && pane.tabs.count == 1)
        }
    }

    private final class Client: DirectoryEventClient {
        var replacement = false
        var subscriptions = 0
        let (started, signal) = AsyncStream<Void>.makeStream()

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            var folder = FolioResource()
            folder.id.source.instanceID = "test"
            folder.id.source.sourceID = "local"
            folder.id.objectID = "folder"
            folder.address.local.path = Data("/root/folder".utf8)
            folder.address.local.kind = .directory
            folder.capabilities.list = true
            let item = BrowserItem(id: "folder", name: "Folder", kind: .directory, resource: folder)
            var root = folder
            root.id.objectID = "root"
            root.address.local.path = Data("/root".utf8)
            if replacement { folder.id.objectID = "replacement" }
            let current = query.location == nil ? root : folder
            return BrowserDirectory(location: current.transferLocation, name: current.id.objectID,
                                    items: query.location == nil ? [item] : [],
                                    cursor: FolioEventCursor(), resource: current)
        }

        func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
            throw DirectoryFailure(.unsupported)
        }

        func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                     receive: (DirectoryChange) async throws -> Bool) async throws {
            subscriptions += 1
            defer { subscriptions -= 1 }
            signal.finish()
            try await Task.sleep(for: .seconds(10))
        }
    }

    @Test func replacementCannotBePromotedOrSubscribedAndDismissalReleasesChild() async throws {
        let client = Client()
        let parent = BrowserState(client: client)
        await parent.loadPending()
        let tab = PaneState(browser: parent).selectedTab
        parent.select(["folder"])
        client.replacement = true
        tab.beginPeek()
        try #require(tab.peek != nil)
        await tab.browser.loadPending()
        #expect(tab.browser.directory == nil && tab.browser.subscriptionID == nil)
        #expect(!tab.canPromotePeek)
        #expect(tab.browser.errorMessage == DirectoryFailure(.stale).message)
        tab.closePeek()
        client.replacement = false
        tab.beginPeek()
        await tab.browser.loadPending()
        try #require(tab.canPromotePeek)
        let released = { [weak browser = tab.peek] in browser == nil }
        // Mirror BrowserView's task(id: subscriptionID) lifetime on dismissal.
        let observing = Task { [browser = tab.browser] in await browser.observeDirectory() }
        for await _ in client.started {}
        #expect(client.subscriptions == 1)
        tab.closePeek()
        observing.cancel()
        await observing.value
        #expect(client.subscriptions == 0)
        #expect(released())
        #expect(tab.browser === parent && parent.selectedIDs == ["folder"])
    }
}
