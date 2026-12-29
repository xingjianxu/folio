#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct ContextMenuTests {
    private func table(_ browser: BrowserState, items: [BrowserItem]? = nil) -> NativeFileTable {
        NativeFileTable(browser: browser, viewport: BrowserViewport(), listing: browser.listing,
                        items: items ?? browser.visibleItems, groups: nil, outline: nil, label: "Test",
                        metrics: .init(rowHeight: 28, spacing: 0)) { _ in AnyView(EmptyView()) }
    }

    @Test func filteredProjectionRightClickRetainsTheDisplayedResource() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, root in
            let shown = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            let other = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            browser.select([other.id])
            let display = table(browser, items: [shown])
            try #require(browser.item(at: 0)?.id != shown.id)
            let hit = try #require(display.pointerHit(at: 0)?.item)
            let target = try #require(ContextMenuTarget(browser: browser, item: hit, layout: nil, presentation: nil))
            #expect(FileMenu(target: target, preview: nil).makeMenu().items.first?.title == "B.txt")
            #expect(target.urls == [root.appending(path: "B.txt")])
            #expect(browser.selectedIDs == [other.id])
            browser.reverseSortOrder()
            await browser.loadPending()
            #expect(target.urls == [root.appending(path: "B.txt")])
            target.perform(.name(.rename))
            #expect(browser.nameEdit?.name == "B.txt")
        }
    }

    @Test func openOnCheckedDirectoryDoesNotFollowUnrelatedFocus() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, root in
            try FileManager.default.createDirectory(at: root.appending(path: "Other"), withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            let folder = try #require(browser.visibleItems.first { $0.name == "subfolder" })
            let other = try #require(browser.visibleItems.first { $0.name == "Other" })
            browser.selectionMode = .checkbox
            browser.setChecked(true, for: folder.id)
            browser.focusRow(other.id)
            let target = try #require(ContextMenuTarget(browser: browser, item: folder, layout: nil, presentation: nil))
            target.perform(.open)
            await browser.loadPending()
            #expect(browser.currentLocation == folder.destination)
        }
    }

    @Test func directoryOpenRejectsStaleMenusAndAmbiguousKeyboardTargets() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, _ in
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            let file = try #require(browser.visibleItems.first { $0.kind == .file })
            let layout = PaneLayout()
            let pane = PaneState(browser: browser)
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let context = CommandContext(layout: layout, presentation: CommandPresentation())
            @MainActor func menu(_ item: BrowserItem?) throws -> NSMenu {
                let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: layout,
                                                            presentation: context.presentation))
                return FileMenu(target: target, preview: nil).makeMenu(settings: .init())
            }
            browser.select([file.id])
            let stale = try menu(folder)
            for title in ["在新 Tab 中打开", "在新面板中打开"] {
                #expect(stale.item(withTitle: title)?.isEnabled == true)
                #expect(try menu(file).item(withTitle: title) == nil)
                #expect(try menu(nil).item(withTitle: title) == nil)
            }
            #expect(!BrowserCommand.openDirectory(.tab).isAvailable(in: context))
            browser.select([file.id, folder.id])
            #expect(!BrowserCommand.openDirectory(.pane).isAvailable(in: context))
            for title in ["在新 Tab 中打开", "在新面板中打开"] {
                #expect(try menu(folder).item(withTitle: title) == nil)
                stale.performActionForItem(at: stale.indexOfItem(withTitle: title))
            }
            browser.select([folder.id])
            browser.isOpening = true
            #expect(try menu(folder).item(withTitle: "在新面板中打开")?.isEnabled == false)
            BrowserCommand.openDirectory(.tab).perform(in: context)
            #expect(pane.tabs.count == 1 && layout.panes.count == 1)
            #expect(browser.selectedIDs == [folder.id])
        }
    }

    @Test func paintUsesOnlyRowsInTheDisplayedProjection() throws {
        let browser = BrowserState()
        browser.selectionMode = .professional
        let items = Array(browser.visibleItems.prefix(3))
        try #require(items.count == 3)
        let display = table(browser, items: Array(items.dropFirst()))
        let firstHit = try #require(display.pointerHit(at: 0)?.item)
        var stroke = try #require(SelectionStroke(browser: browser, row: 0, item: firstHit))
        stroke.extend(to: 1, in: browser, itemAtRow: display.item(at:))
        #expect(browser.selectedIDs == [items[1].id, items[2].id])
        #expect(browser.focusedID == items[2].id)
    }

    @Test func ordinaryRightMouseDownDoesNotWaitForDragRecognition() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["File.txt"]) { browser, _ in
            let item = try #require(browser.visibleItems.first { $0.name == "File.txt" })
            let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
            let outline = BrowserOutline()
            let press = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                                                       timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                       clickCount: 1, pressure: 1))
            let commandPress = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero,
                                                              modifierFlags: [.command], timestamp: 0, windowNumber: 0,
                                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            #expect(!outline.prepareSecondaryDrag(press, target: target))
            #expect(outline.prepareSecondaryDrag(commandPress, target: target))
        }
    }

    @Test func onlyThePaneOwningTheHitMayShowItsMenu() {
        let browser = BrowserState()
        let empty = FileContextMenu(browser: BrowserState())
        let viewport = BrowserViewport()
        let list = FileContextMenu(browser: browser, viewport: viewport)
        let table = NSTableView()
        let other = NSTableView()
        #expect(!list.acceptsHit(in: nil))
        #expect(!list.acceptsHit(in: table))
        viewport.attach(table, browser: browser)
        #expect(list.acceptsHit(in: table))
        #expect(!list.acceptsHit(in: other))
        #expect(!list.acceptsHit(in: nil))
        #expect(!empty.acceptsHit(in: table))
        #expect(empty.acceptsHit(in: nil))
    }

    @Test func unselectedRowDoesNotTouchFocusUntilCommandIsChosen() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["First.txt", "Second.txt"]) { browser, folder in
            let first = try #require(browser.visibleItems.first { $0.name == "First.txt" })
            let item = try #require(browser.visibleItems.first { $0.name == "Second.txt" })
            browser.select([first.id])
            let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
            let menu = FileMenu(target: target, preview: { _ in }).makeMenu()
            #expect(menu.allowsContextMenuPlugIns)
            #expect(menu.items.first?.title == "Second.txt")
            #expect(menu.item(withTitle: "重命名…")?.isEnabled == true)
            #expect(menu.item(withTitle: "打开方式")?.submenu?.item(withTitle: "其他应用…") != nil)
            let alternate = try #require(menu.item(withTitle: "复制完整路径"))
            #expect(alternate.isAlternate)
            #expect(alternate.keyEquivalentModifierMask == .option)
            let host = FileContextMenu.Host()
            host.target = target
            #expect(host.validRequestor(forSendType: .fileURL, returnType: nil) != nil)
            #expect(host.validRequestor(forSendType: .fileURL, returnType: .string) == nil)
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            #expect(host.writeSelection(to: pasteboard, types: [.fileURL]))
            let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
            #expect(urls == [folder.appending(path: "Second.txt")])
            #expect(browser.selectedIDs == [first.id])
            #expect(browser.focusedID == first.id)
            let preview = try #require(LocalPreview(browser: browser, focus: target.items.first?.id))
            #expect(preview.url(in: browser) == folder.appending(path: "Second.txt"))
            preview.restore()
            #expect(browser.focusedID == first.id)
            target.perform(.name(.rename))
            #expect(browser.nameEdit?.name == "Second.txt")
        }
    }

    @Test func openWithQueriesTheClickedFileOnlyWhenRequested() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.png"]) { browser, folder in
            let first = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let second = try #require(browser.visibleItems.first { $0.name == "B.png" })
            let app = folder.appending(path: "Example.app")
            var requests: [URL] = []
            @MainActor func choices(_ item: BrowserItem) throws -> NSMenu {
                let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
                let fileMenu = FileMenu(target: target, preview: nil, applications: { url in
                    requests.append(url)
                    return (app, [app])
                })
                let menu = fileMenu.makeMenu(settings: .init())
                return try #require(menu.item(withTitle: "打开方式")?.submenu)
            }

            browser.select([first.id])
            let stale = try choices(first)
            let current = try choices(second)
            #expect(requests.isEmpty)
            current.delegate?.menuNeedsUpdate?(current)
            current.delegate?.menuNeedsUpdate?(current)
            #expect(requests == [folder.appending(path: "B.png")])
            #expect(current.items.first?.title == "Example（默认）")
            #expect(current.items.last?.title == "其他应用…")
            #expect(browser.selectedIDs == [first.id])

            browser.select([first.id, second.id])
            stale.delegate?.menuNeedsUpdate?(stale)
            current.performActionForItem(at: 0)
            #expect(browser.selectedIDs == [first.id, second.id])
            #expect(!browser.isOpening)
            let multiple = try choices(second)
            multiple.delegate?.menuNeedsUpdate?(multiple)
            #expect(multiple.items.last?.title == "其他应用…")
            #expect(requests.count == 1)
        }
    }

    @Test func multipleSelectionAndBackgroundUseDifferentCommands() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["First.txt", "Second.txt"]) { browser, _ in
            let files = browser.visibleItems.filter { $0.kind == .file }
            browser.select(Set(files.map(\.id)))
            let item = try #require(browser.visibleItems.first { $0.kind == .file })
            let selected = try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
            let menu = FileMenu(target: selected, preview: { _ in }).makeMenu()
            #expect(menu.items.first?.title == "已选择 2 项")
            #expect(menu.item(withTitle: "重命名…")?.isEnabled == false)
            #expect(menu.item(withTitle: selected.deletionTitle)?.isEnabled == true)
            #expect(menu.item(withTitle: "快速查看") == nil)
            #expect(selected.urls?.map(\.lastPathComponent) == files.map(\.name))
            let blank = try #require(ContextMenuTarget(browser: browser, item: nil, layout: nil, presentation: nil))
            let background = FileMenu(target: blank, preview: nil).makeMenu()
            #expect(background.item(withTitle: "新建文件夹…")?.isEnabled == true)
            #expect(background.item(withTitle: "打开") == nil)
            #expect(!blank.allows(.delete))
            #expect(blank.urls == nil)
            blank.perform(.name(.newFolder))
            #expect(browser.nameEdit?.command == .newFolder)
            #expect(browser.nameEdit?.selection == nil)
            #expect(browser.selectedIDs == Set(files.map(\.id)))
            browser.nameEdit = nil
            selected.perform(.delete)
            let deletion = try #require(browser.deletion)
            #expect((deletion.trash + deletion.permanent).count == 2)
            #expect(selected.deletionTitle == (deletion.permanent.isEmpty ? "移入废纸篓…" : "永久删除…"))
            deletion.cancel(in: browser)
        }
    }

    @Test func directoryShortcutsKeepEvictedSelectionsButRejectOldPointerHits() async throws {
        try await LocalBrowserFixture.withBrowser(files: (0..<400).map { "Z-\($0).txt" }) { browser, _ in
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            let pane = PaneState(browser: browser)
            let layout = PaneLayout()
            layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
            let context = CommandContext(layout: layout, presentation: CommandPresentation())
            browser.select([folder.id])
            let target = try #require(ContextMenuTarget(browser: browser, item: folder, layout: layout,
                                                        presentation: context.presentation))
            browser.showRows(390..<400)
            await browser.prefetch()
            try #require(!browser.visibleItems.contains { $0.id == folder.id })
            #expect(!layout.openDirectoryTab(item: folder, in: browser))
            #expect(!target.allows(.openDirectory(.pane)))
            let resolver = ShortcutResolver(profile: .init())
            let tab = KeyboardShortcut("j", modifiers: [.command, .option])
            let split = KeyboardShortcut("u", modifiers: [.command, .option])
            try resolver.register(.init(.openDirectory(.tab), [tab], scope: .directory))
            try resolver.register(.init(.openDirectory(.pane), [split], scope: .directory))
            try #require(resolver.handle(tab, in: context))
            await pane.browser.loadPending()
            #expect(pane.browser.currentLocation == folder.destination)
            pane.closeTab(pane.selectedTab.id)
            try #require(resolver.handle(split, in: context))
            await layout.activePane.browser.loadPending()
            #expect(layout.activePane.browser.currentLocation == folder.destination)
            #expect(layout.panes.count == 2 && browser.selectedIDs == [folder.id])
        }
    }

    @Test func cachedSelectionIsPreservedAfterAnUnselectedRowMenu() async throws {
        let files = (0..<400).map { "File \($0).txt" }
        try await LocalBrowserFixture.withBrowser(files: files) { browser, _ in
            let first = try #require(browser.item(at: 0))
            browser.select([first.id])
            browser.showRows(390..<400)
            await browser.prefetch()
            try #require(browser.item(at: 0) == nil)
            let last = try #require(browser.item(at: 399))
            let target = try #require(ContextMenuTarget(browser: browser, item: last, layout: nil, presentation: nil))
            #expect(target.items.first?.id == last.id)
            #expect(target.allows(.name(.rename)))
            #expect(browser.focusedID == first.id)
            #expect(table(browser).pointerHit(at: 0) == nil)
            browser.select([first.id, last.id])
            let multiple = try #require(ContextMenuTarget(browser: browser, item: last, layout: nil, presentation: nil))
            #expect(multiple.items.map(\.id) == [first.id, last.id])
            #expect(!multiple.allows(.name(.rename)))
            #expect(!target.allows(.delete))
        }
    }

    @Test func replacedRowDisconnectAndStaleLayoutAreRejected() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["File.txt"]) { browser, folder in
            let item = try #require(browser.visibleItems.first { $0.kind == .file })
            let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
            #expect(target.allows(.delete))
            let original = folder.appending(path: "File.txt")
            try FileManager.default.moveItem(at: original, to: folder.appending(path: "Other.txt"))
            try Data().write(to: original)
            browser.retryLoad()
            await browser.loadPending()
            target.perform(.delete)
            #expect(browser.deletion == nil)
            #expect(target.urls == nil)
            let replacement = try #require(browser.visibleItems.first { $0.name == "File.txt" })
            let live = try #require(ContextMenuTarget(browser: browser, item: replacement, layout: nil, presentation: nil))
            #expect(live.allows(.open))
            try FileManager.default.removeItem(at: original)
            browser.retryLoad()
            await browser.loadPending()
            #expect(!live.allows(.open))
            #expect(live.urls == nil)
        }
        let layout = PaneLayout()
        let left = layout.left.browser
        layout.toggleSplit()
        let target = try #require(ContextMenuTarget(browser: left, item: nil, layout: layout,
                                                    presentation: CommandPresentation()))
        target.perform(.reverseSort)
        #expect(!left.isAscending)
        #expect(layout.activePane === layout.right)
        layout.swapDirection()
        target.perform(.reverseSort)
        #expect(!left.isAscending)
        #expect(table(left).pointerHit(at: 1500) == nil)
    }

    @Test func pinMenuUsesClickedItemsAndRechecksSelectionBeforeWriting() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.jpg"]) { browser, _ in
            let file = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let image = try #require(browser.visibleItems.first { $0.name == "B.jpg" })
            let folder = try #require(browser.visibleItems.first { $0.kind == .directory })
            @MainActor func menu(_ item: BrowserItem?) throws -> NSMenu {
                let target = try #require(ContextMenuTarget(browser: browser, item: item, layout: nil, presentation: nil))
                return FileMenu(target: target, preview: nil).makeMenu(settings: .init())
            }
            browser.select([file.id])
            let single = try menu(image)
            let pin = try #require(single.item(withTitle: "置顶"))
            #expect(pin.isEnabled && pin.image != nil)
            #expect(browser.selectedIDs == [file.id])
            single.performActionForItem(at: single.index(of: pin))
            #expect(browser.isPinned(image.id) && !browser.isPinned(file.id))
            let earlier = try menu(image)
            let unpin = try #require(earlier.item(withTitle: "取消置顶"))
            BrowserCommand.toggleItemPin.perform(in: CommandContext(browser: browser))
            earlier.performActionForItem(at: earlier.index(of: unpin))
            #expect(!browser.isPinned(image.id))
            BrowserCommand.toggleItemPin.perform(in: CommandContext(browser: browser))
            #expect(try menu(nil).item(withTitle: "置顶") == nil)
            browser.select([image.id, folder.id])
            let mixed = try menu(folder)
            let pinBoth = try #require(mixed.item(withTitle: "置顶"))
            mixed.performActionForItem(at: mixed.index(of: pinBoth))
            #expect(browser.isPinned(folder.id) && browser.isPinned(image.id))
            let stale = try menu(image)
            let cancel = try #require(stale.item(withTitle: "取消置顶"))
            browser.select([file.id])
            stale.performActionForItem(at: stale.index(of: cancel))
            #expect(browser.isPinned(folder.id) && browser.isPinned(image.id) && !browser.isPinned(file.id))
        }
    }
}
#endif
