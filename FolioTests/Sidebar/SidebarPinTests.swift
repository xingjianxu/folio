import Foundation
import Testing
@testable import Folio

@MainActor
struct SidebarPinTests {
    @Test func sameNamesRemainDistinctAcrossDirectoriesAndBrowsers() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Cover.jpg"]) { first, folder in
            try Data().write(to: folder.appending(path: "subfolder/Cover.jpg"))
            let files = try #require(first.localFiles)
            let second = BrowserState(client: LocalDirectorySource(context: files.context))
            await second.loadPending()
            let root = try #require(first.currentLocation)
            let original = try #require(first.visibleItems.first { $0.name == "Cover.jpg" })
            let destination = try #require(first.visibleItems.first { $0.kind == .directory }?.destination)
            let originalTarget = try #require(ContextMenuTarget(browser: first, item: original, layout: nil, presentation: nil))
            originalTarget.perform(.toggleItemPin)
            #expect(second.isPinned(original.id))
            #expect(second.navigate(to: destination))
            await second.loadPending()
            let other = try #require(second.visibleItems.first)
            let otherTarget = try #require(ContextMenuTarget(browser: second, item: other, layout: nil, presentation: nil))
            otherTarget.perform(.toggleItemPin)
            let source = files.context.source
            let pins = SidebarPin.merged(first.pinStore.sidebarPins(for: source))
            #expect(pins.map(\.name) == ["Cover.jpg", "Cover.jpg"])
            #expect(Set(pins.map(\.id)).count == 2)
            let originalPin = try #require(pins.first { $0.resource?.reference.id == original.resource?.id })
            try await originalPin.activate(in: second, reveal: true)
            await second.loadPending()
            #expect(second.currentLocation == root)
            #expect(second.selectedIDs == [original.id])
            #expect(first.selectedIDs == [original.id])
            try await originalPin.unpin(in: second)
            #expect(!first.isPinned(original.id))
            let remaining = first.pinStore.sidebarPins(for: source)
            #expect(remaining.count == 1)
            #expect(remaining.first?.resource?.reference.id == other.resource?.id)
        }
    }

    @Test func legacyPinRecoversByIdentityAndRejectsReplacement() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["draft.txt"]) { browser, folder in
            let source = try #require(browser.localFiles?.context.source)
            let draft = try #require(browser.visibleItems.first { $0.name == "draft.txt" })
            let scope = try #require(browser.pinScope)
            let store = browser.pinStore
            let legacy = DirectoryPins(entries: [draft.id: .init()])
            try store.save(legacy, for: scope)
            await store.restoreLegacyPins(for: source)
            let reopened = DirectoryPinStore(fileURL: store.fileURL)
            let pin = try #require(reopened.sidebarPins(for: source).first)
            #expect(pin.name == draft.name)
            #expect(pin.resource?.reference.id == draft.resource?.id)
            let opener = BrowserOpenTests.Handler()
            let file = folder.appending(path: "draft.txt")
            try await pin.activate(in: browser, reveal: false, opener: opener)
            #expect(opener.calls.map { $0.0 } == [file])
            try FileManager.default.moveItem(at: file, to: folder.appending(path: "previous.txt"))
            try Data("replacement".utf8).write(to: file)
            for reveal in [true, false] {
                await #expect(throws: DirectoryFailure.self) {
                    try await pin.activate(in: browser, reveal: reveal, opener: opener)
                }
            }
            #expect(opener.calls.count == 1)
            #expect(browser.selectedIDs.isEmpty)
            try await pin.unpin(in: browser)
            #expect(store.sidebarPins(for: source).isEmpty)
        }
    }

    @Test func collectionPinsFollowWorkspaceAndMergeOnlyIdenticalFiles() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let files = try #require(browser.localFiles)
            let library = files.context.information
            let workspace = UUID()
            let collection = try await files.collections.create(name: "Review", workspaceID: workspace)
            let item = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            let reference = try SavedResource(#require(item.resource))
            try await files.collections.add([reference], to: collection)
            let member = try #require(try await files.collections.get(collection).members.first)
            try await files.collections.changeMember(member.folioID, in: collection, to: .pin)
            #expect(try await library.sidebarPins(in: UUID()).isEmpty)
            let collected = try await library.sidebarPins(in: workspace)
            #expect(collected.map(\.name) == ["B.txt"])
            let order = browser.sortedItems.map(\.id)
            let grouped = browser.groupedSnapshot(for: browser.sortedItems).orderedItems.map(\.id)
            let itemTarget = try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
            itemTarget.perform(.toggleItemPin)
            #expect(browser.sortedItems.map(\.id) == order)
            #expect(browser.groupedSnapshot(for: browser.sortedItems).orderedItems.map(\.id) == grouped)
            let pins = SidebarPin.merged(collected + browser.pinStore.sidebarPins(for: files.context.source))
            #expect(pins.count == 1)
            #expect(browser.openCollection(id: collection))
            await browser.loadPending()
            let pin = try #require(pins.first)
            try await pin.activate(in: browser, reveal: true)
            await browser.loadPending()
            #expect(browser.collectionID == nil)
            #expect(browser.selectedIDs == [item.id])
            try await pin.unpin(in: browser)
            #expect(try await library.sidebarPins(in: workspace).isEmpty)
            #expect(!browser.isPinned(item.id))
            #expect(try await files.collections.get(collection).members.count == 1)
        }
    }

    @Test func unpinFromAnotherPaneUpdatesTheOpenCollection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Paper.txt"]) { browser, _ in
            let files = try #require(browser.localFiles)
            let service = files.collections
            let item = try #require(browser.visibleItems.first { $0.name == "Paper.txt" })
            let album = try await service.create(name: "Notes")
            try await service.add([SavedResource(#require(item.resource))], to: album)
            let member = try #require(try await service.get(album).members.first)
            try await service.changeMember(member.folioID, in: album, to: .pin)
            let other = BrowserState(client: files)
            await other.loadPending()
            #expect(other.openCollection(id: album))
            await other.loadPending()
            other.select([item.id])
            let watcher = Task { await other.observeCollectionPins() }
            defer { watcher.cancel() }
            let pin = try #require(try await files.context.information.sidebarPins(in: UUID()).first)
            #expect(other.isPinned(item.id))
            try await pin.unpin(in: browser)
            let deadline = ContinuousClock.now + .seconds(3)
            while other.isPinned(item.id), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(!other.isPinned(item.id))
            try await service.changeMember(member.folioID, in: album, to: .pin)
            while !other.isPinned(item.id), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(other.isPinned(item.id))
            #expect(other.selectedIDs == [item.id])
            #expect(other.requestID == nil)
        }
    }
}
