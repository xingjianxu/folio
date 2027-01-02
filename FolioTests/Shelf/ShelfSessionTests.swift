import Foundation
import Testing
@testable import Folio

@MainActor
struct ShelfSessionTests {
    private let root = URL.temporaryDirectory.appending(path: "s\(UUID().uuidString.prefix(8))")
    private func makeStore() throws -> ShelfStore {
        try ShelfStore(url: root.appending(path: "shelves.json"))
    }

    @Test func windowsShareReferencesButKeepIndependentDestinationsAndRowFocus() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt", "C.txt"]) { browser, _ in
            let windows = try WindowSessionStore(url: root.appending(path: "windows.json"))
            let store = try makeStore()
            let a = ShelfSession(store: store, window: windows.open(UUID(), multiple: false) { _ in })
            let b = ShelfSession(store: store, window: windows.open(UUID(), multiple: true) { _ in })
            let items = browser.visibleItems.filter { $0.kind == .file }
            let first = try #require(items.first)
            let original = a.current.id
            await a.collect(items, into: original, in: a.window.space)
            let ids = a.current.entries.map(\.id)
            #expect(ids.count == 3)
            #expect(b.current.entries.map(\.id) == ids)
            #expect(b.focus == nil)
            #expect(a.focus == ids.last)
            await a.collect([first], into: original, in: a.window.space)
            #expect(a.focus == ids.first)
            #expect(a.showsPopover)
            #expect(!b.showsPopover)
            a.showsPopover = false
            a.window.workspace.layout.openTool(.shelf)
            #expect(a.current.entries.map(\.id) == ids)
            let before = a.revision
            await a.collect([first], into: original, in: a.window.space)
            #expect(a.revision > before)
            #expect(!a.showsPopover)
            let project = SpaceConfiguration(name: "项目")
            try windows.addSpace(project, activatingIn: a.window)
            let shelf = try await store.add(named: "封面", for: project)
            a.select(shelf)
            await a.collect([first], into: shelf, in: a.window.space)
            #expect(a.current.entries.count == 1)
            #expect(b.shelves.map(\.id) == [original])
            try windows.activate(b.window.space.id, in: a.window)
            #expect(a.current.id == original)
            #expect(a.current.entries.map(\.id) == ids)
        }
    }

    @Test func recheckingOriginalBeforePreviewRejectsReplacementAndRecovers() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await LocalBrowserFixture.withBrowser(files: ["File.txt"]) { browser, directory in
            let session = try ShelfSession(store: makeStore(), window: WindowSession())
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "File.txt" })
            let id = session.current.id
            await session.collect([item], into: id, in: session.window.space)
            let entry = try #require(session.current.entries.first)
            let path = directory.appending(path: item.name)
            let original = directory.appending(path: "subfolder/File.txt")
            let first = await session.preview(entry, in: id, using: localFiles)
            #expect(first?.path == path.path)
            try FileManager.default.moveItem(at: path, to: original)
            try Data("replacement".utf8).write(to: path)
            let replaced = await session.preview(entry, in: id, using: localFiles)
            #expect(replaced == nil)
            #expect(try makeStore().visible().first?.entries.first?.problem == .changed)
            try FileManager.default.removeItem(at: path)
            let missing = await session.preview(entry, in: id, using: localFiles)
            #expect(missing == nil)
            #expect(session.current.entries.first?.problem == .unavailable)
            try FileManager.default.moveItem(at: original, to: path)
            let restored = await session.preview(entry, in: id, using: localFiles)
            #expect(restored?.path == path.path)
            #expect(session.current.entries.first?.problem == nil)
        }
    }

    #if os(macOS)
    @Test func appendDuringDragDeduplicatesAndRejectsStaleBatchWithoutChangingSelection() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, directory in
            let session = try ShelfSession(store: makeStore(), window: WindowSession())
            let localFiles = try #require(browser.localFiles)
            let a = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let b = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.select([a.id])
            var drag = ShelfDragSelection([a])
            drag.append(b)
            drag.append(a)
            #expect(drag.items.map(\.id) == [a.id, b.id])
            let files = try drag.files()
            await session.drop(files, using: localFiles)
            #expect(session.current.entries.map(\.name) == [a.name, b.name])
            #expect(browser.selectedIDs == [a.id])
            session.select(try await session.store.add(named: "新暂存区"))
            let path = directory.appending(path: b.name)
            try FileManager.default.moveItem(at: path, to: directory.appending(path: "subfolder/B.txt"))
            try Data("other".utf8).write(to: path)
            await session.drop(files, using: localFiles)
            #expect(session.current.entries.isEmpty)
            #expect(session.error != nil)
            await session.drop(TransferSources(sources: [.localFile(Data(path.path.utf8))]), using: localFiles)
            #expect(session.current.entries.map(\.name) == [b.name])
            #expect(session.error == nil)
        }
    }
    #endif

    @Test func shelfCanFloatAndRestoresWithoutBecomingAFileTarget() throws {
        let window = WindowSession()
        let layout = window.workspace.layout
        let shelf = layout.openTool(.shelf)
        layout.setFloating(true, for: shelf)
        #expect(layout.floatingTools.first === shelf)
        #expect(layout.targetPane == nil)
        let encoded = try JSONEncoder().encode(window.snapshot)
        let stored = try JSONDecoder().decode(SavedWindow.self, from: encoded)
        let reopened = stored.restore().layout
        guard case let .tool(restored) = reopened.root.leaves.last else {
            Issue.record("未恢复暂存面板")
            return
        }
        #expect(restored.content == .shelf)
        #expect(restored.id == shelf.id)
        #expect(reopened.targetPane == nil)
        #expect(reopened.panes.count == 1)
        let context = CommandContext(layout: reopened, presentation: CommandPresentation(), focus: .shelf)
        #expect(!BrowserCommand.delete.isAvailable(in: context))
        #expect(!BrowserCommand.collect.isAvailable(in: context))
    }
}
