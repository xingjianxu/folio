import Foundation
import Testing
@testable import Folio

@MainActor
struct SpringNavigationTests {
    private final class Client: DirectoryClient {
        var reply: () -> Void = {}
        var replaced = false

        func folder(_ path: String) -> FolioResource {
            var folder = FolioResource()
            folder.id.source.sourceID = "local"
            folder.id.source.instanceID = "test"
            folder.id.objectID = path
            folder.address.local.kind = .directory
            folder.address.local.path = Data(path.utf8)
            folder.capabilities.read = true
            folder.capabilities.write = true
            folder.capabilities.list = true
            folder.capabilities.delete = true
            return folder
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            let location = try #require(query.location)
            let path = try #require(location.fileLocation?.address.local.path)
            let name = String(decoding: path, as: UTF8.self)
            var resource = folder(name)
            if replaced { resource.id.objectID = "replacement" }
            reply()
            return BrowserDirectory(location: location, name: name, items: [], resource: resource)
        }
    }

    @Test func temporaryTabsAndFoldersAreIsolatedFromSelectionHistoryAndOtherPanes() async throws {
        let spring = SpringNavigation()
        let first = PaneState(), other = PaneState()
        let start = first.selectedTab
        let destination = first.addTab()
        destination.browser.navigate(to: SampleDirectorySource.cover)
        first.selectTab(start.id)
        let client = Client()
        let view = ObjectIdentifier(first)
        spring.enter(1, view: view, in: first)
        spring.switchTab(destination, from: view)
        #expect(spring.displayedTab(in: first) === destination)
        #expect(spring.browser(in: other) === other.browser)
        let folder = client.folder("/art")
        await spring.open(folder, from: view, using: client)
        #expect(spring.browser(in: first).currentLocation == folder.transferLocation)
        let nested = client.folder("/art/final")
        await spring.open(nested, from: view, using: client)
        #expect(spring.browser(in: first).currentLocation == nested.transferLocation)
        #expect(first.selectedTab === start)
        #expect(destination.browser.currentLocation == SampleDirectorySource.cover)
        spring.end(1)
        #expect(spring.browser(in: first) === start.browser)
        #expect(destination.browser.goBack())
        #expect(destination.browser.currentLocation == SampleDirectorySource.root)
    }

    @Test func oneDragKeepsIdentityAcrossTabAndTwoLevelsAndSubmitsToVisibleFolder() async throws {
        let client = Client()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let first = root.appending(path: "Album")
        let second = first.appending(path: "Cover")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appending(path: "Draft.txt")
        try Data("Original".utf8).write(to: input)
        var file = client.folder(input.path)
        file.address.local.kind = .file
        file.capabilities.list = false
        let source = file.id.source
        let page: TransferSources.Page = { request in
            var response = FolioDirectoryPage()
            response.directory = client.folder(String(decoding: request.location.address.local.path, as: UTF8.self))
            if response.directory.address == client.folder(root.path).address {
                var entry = FolioDirectoryEntry()
                entry.resource = file
                response.entries = [entry]
                response.total = 1
            }
            return response
        }

        let files = TransferSources(sources: [.localFile(Data(input.path.utf8))])
        let spring = SpringNavigation()
        let pane = PaneState()
        let tab = pane.selectedTab
        pane.addTab()
        let strip = ObjectIdentifier(tab)
        let view = ObjectIdentifier(pane)
        spring.enter(9, view: strip, in: pane)
        let original = try await spring.resolve(files, in: source, page: page)
        spring.switchTab(tab, from: strip)
        spring.leave(strip)
        spring.enter(9, view: view, in: pane)
        let batch = try await spring.resolve(files, in: source) { _ in
            Issue.record("Crossing views must not rebind the source")
            throw DirectoryFailure(.stale)
        }
        #expect(batch.items.map(\.id) == original.items.map(\.id))
        for folder in [first, second] {
            await spring.open(client.folder(folder.path), from: view, using: client)
            #expect(spring.browser(in: pane).currentLocation == client.folder(folder.path).transferLocation)
        }
        let target = try #require(spring.browser(in: pane).directory?.resource)
        let drop = BrowserDrop(source: source, button: .primary, modifiers: [], allowed: [.copy, .move])
        #expect(drop.decision(for: batch, to: target) == .perform(.move))
        #expect(spring.beginSubmission(from: view))
        let action = try await drop.action(.move, preview: batch, to: target, page: page)
        let request = try action.request(in: source.instanceID)
        #expect(request.destination.address == client.folder(second.path).address)
        #expect(request.sources.map(\.id) == [file.id])
        spring.finish(9, accepted: true)
        #expect(pane.selectedTab === tab)
    }

    @Test func changingTargetsCancelsOldReadsAndCannotAcceptReplacements() async {
        let spring = SpringNavigation()
        let pane = PaneState()
        let client = Client()
        let view = ObjectIdentifier(pane)
        spring.enter(1, view: view, in: pane)
        client.replaced = true
        await spring.open(client.folder("/replaced"), from: view, using: client)
        #expect(spring.browser(in: pane) === pane.browser)
        client.replaced = false
        client.reply = { spring.leave(view) }
        await spring.open(client.folder("/slow"), from: view, using: client)
        #expect(spring.browser(in: pane) === pane.browser)
        #expect(!spring.beginSubmission(from: view))
        spring.end(1)
    }

    @Test(arguments: [true, false])
    func onlySuccessfulSubmissionKeepsTab(_ accepted: Bool) {
        let spring = SpringNavigation()
        let pane = PaneState()
        let first = pane.selectedTab
        let second = pane.addTab()
        let view = ObjectIdentifier(pane)
        spring.enter(3, view: view, in: pane)
        spring.switchTab(first, from: view)
        #expect(spring.beginSubmission(from: view))
        spring.leave(view)
        spring.end(3)
        #expect(spring.displayedTab(in: pane) === first)
        #expect(!spring.beginSubmission(from: view))
        spring.finish(3, accepted: accepted)
        #expect(pane.selectedTab === (accepted ? first : second))
    }

    @Test func crossingBetweenTreeNodesRestoresOnlyTemporaryBranches() async throws {
        let tree = DirectoryTree(roots: [SampleDirectorySource.projects])
        let root = try #require(tree.roots.first)
        await root.expand()
        let child = try #require(root.children.first)
        let spring = SpringNavigation()
        spring.enter(4, view: ObjectIdentifier(root), in: nil)
        await spring.expand(root, from: ObjectIdentifier(root), using: nil)
        spring.leave(ObjectIdentifier(root))
        spring.enter(4, view: ObjectIdentifier(child), in: nil)
        await spring.expand(child, from: ObjectIdentifier(child), using: nil)
        #expect(child.isExpanded)
        spring.leave(ObjectIdentifier(child))
        // The delayed departure task may start late while the full suite is running.
        let deadline = ContinuousClock.now + .seconds(2)
        while child.isExpanded && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(root.isExpanded)
        #expect(!child.isExpanded)
    }

    @Test func hoveringAncestorKeepsItsButtonStableAndLeavingRestoresScroll() async {
        let spring = SpringNavigation()
        let pane = PaneState()
        let other = PaneState()
        let path = ObjectIdentifier(pane)
        let table = ObjectIdentifier(pane.browser)
        let client = Client()
        let folder = client.folder("/ancestor")
        spring.enter(7, view: path, in: pane)
        spring.describe("1 项", from: path, for: pane.browser)
        var offset = 5
        spring.rememberScroll(path) { offset = 5 }
        offset = 25
        spring.rememberScroll(path) { offset = 25 }
        await spring.open(folder, from: path, using: client, keepPath: true)
        #expect(spring.browser(in: pane).currentLocation == folder.transferLocation)
        #expect(spring.path(in: pane) === pane.browser)
        #expect(spring.description(in: pane) == "1 项")
        #expect(spring.description(in: other) == nil)
        spring.leave(path)
        spring.enter(7, view: table, in: pane)
        #expect(spring.path(in: pane).currentLocation == folder.transferLocation)
        #expect(spring.description(in: pane) == nil)
        spring.end(6)
        #expect(offset == 25)
        spring.end(7)
        #expect(offset == 5)
        #expect(spring.browser(in: pane) === pane.browser)
    }

    @Test func movingAcrossAWideRowDoesNotTriggerSpringLoading() {
        var hover = SpringNavigation.Hover()
        for x in 0...20 {
            let point = CGPoint(x: x * 10, y: 4)
            let ready = hover.ready(at: point, changed: false, now: Double(x) * 0.1)
            #expect(!ready)
        }
        let point = CGPoint(x: 201, y: 4)
        let short = hover.ready(at: point, changed: false, now: 2.7)
        let settled = hover.ready(at: point, changed: false, now: 3.0)
        let changed = hover.ready(at: point, changed: true, now: 3.1)
        #expect(!short && settled && !changed)
    }

    @Test func scrollsOnlyNearEdges() {
        #expect(SpringNavigation.scrollStep(at: -1, length: 200) == nil)
        #expect(SpringNavigation.scrollStep(at: 5, length: 200) == -15)
        #expect(SpringNavigation.scrollStep(at: 70, length: 200) == nil)
        #expect(SpringNavigation.scrollStep(at: 190, length: 200) == 10)
        #expect(SpringNavigation.scrollStep(at: 205, length: 200) == nil)
    }
}
