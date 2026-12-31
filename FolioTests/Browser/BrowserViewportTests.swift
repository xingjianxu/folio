#if os(macOS)
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct BrowserViewportTests {
    @Test(arguments: [5, 801])
    func disclosureKeepsParentRowAndMovesSelectionWithFile(children: Int) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "Z.txt"]) { browser, folder in
            let parent = try #require(browser.item(at: 1))
            try #require(parent.name == "subfolder")
            let last = try #require(browser.item(at: 2))
            browser.select([last.id])
            for index in 0..<children {
                try Data().write(to: folder.appending(path: "subfolder/child-\(index).txt"))
            }
            let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
            let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems))
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            let table = try #require(descendant(BrowserOutline.self, in: host))
            let row = try #require(table.rowView(atRow: 1, makeIfNecessary: true))
            let button = try #require(descendant(FileDisclosure.Button.self, in: row))
            let trailing = try #require(table.item(atRow: 2))
            for expanded in [true, false, true, false] {
                button.disclose()
                host.layoutSubtreeIfNeeded()
                await browser.outline.branches[parent.id]?.reader?.value
                host.layoutSubtreeIfNeeded()
                let expected = expanded ? children + 3 : 3
                #expect(table.numberOfRows == expected)
                #expect(table.rowView(atRow: 1, makeIfNecessary: true) === row)
                #expect(descendant(FileDisclosure.Button.self, in: row) === button)
                #expect(button.state == (expanded ? .on : .off))
                #expect(table.source?.item(at: 2)?.name == (expanded ? "child-0.txt" : "Z.txt"))
                // When the whole branch fits, the following native row must
                // move with its file so AppKit can slide it out of the way.
                if children == 5 { #expect(table.row(forItem: trailing) == expected - 1) }
                #expect(table.selectedRow == expected - 1)
                #expect(table.source?.item(at: table.selectedRow)?.id == last.id)
            }
        }
    }

    @Test func disclosureTurnsOnlyForTheSameFolderWithMotionEnabled() throws {
        let browser = BrowserState()
        let folder = BrowserItem(id: "folder", name: "Folder", kind: .directory)
        let button = FileDisclosure.Button(frame: NSRect(x: 0, y: 0, width: 14, height: 18))
        let chevron = try #require(button.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        func show(_ owner: BrowserState, expanded: Bool, reduceMotion: Bool = false) {
            let value = FileDisclosure(browser: owner, item: folder, expanded: expanded) { _ in }
            button.show(value, reduceMotion: reduceMotion)
        }
        show(browser, expanded: false)
        #expect(chevron.animation(forKey: "turn") == nil)
        show(browser, expanded: true)
        #expect(chevron.animation(forKey: "turn")?.duration == FileDisclosure.duration)
        #expect(chevron.transform.m12 == 1)
        show(browser, expanded: false, reduceMotion: true)
        #expect(chevron.animation(forKey: "turn") == nil)
        #expect(chevron.transform.m12 == 0)
        show(browser, expanded: true)
        show(BrowserState(), expanded: false)
        #expect(chevron.animation(forKey: "turn") == nil)
        #expect(button.state == .off)
    }

    private func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = descendant(type, in: child) { return match }
        }
        return nil
    }

    @Test func nativeHeaderSeparatesFileAndColumnHits() throws {
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let table = try #require(descendant(BrowserOutline.self, in: host))
        let header = try #require(table.headerView as? FileTableHeader)
        #expect(header.tableView === table)
        let name = header.headerRect(ofColumn: 0)
        let edge = header.convert(NSPoint(x: name.maxX, y: name.midY), to: nil)
        let button = header.convert(NSPoint(x: 74, y: name.midY), to: nil)
        #expect(host.hitTest(edge) === header)
        #expect(host.hitTest(button) !== header)
        #expect(!table.containsFilePoint(edge))
        #expect(!table.hasColumnOverflow)
        #expect(table.displayedColumns == table.source?.columns?.columns)
        #expect(table.tableColumns.allSatisfy { $0.resizingMask.contains(.userResizingMask) })

        browser.listLayout = browser.viewConfiguration.listColumns
        browser.listNameWidth = 700
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(table.enclosingScrollView)
        let clip = scroll.contentView
        try #require(table.hasColumnOverflow)
        clip.scroll(to: NSPoint(x: 175, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        host.layoutSubtreeIfNeeded()
        #expect(clip.bounds.minX == 175)
        let heading = header.convert(header.headerRect(ofColumn: 2), to: nil)
        let body = table.convert(table.rect(ofColumn: 2), to: nil)
        #expect(heading.minX == body.minX)
        #expect(heading.width == body.width)
        #expect(header.superview?.bounds.minX == clip.bounds.minX)
    }

    @Test func selectionStrokeEndsOnHeaderWithoutSelectingOffscreenRows() throws {
        let items = (0..<80).map { BrowserItem(id: "\($0)", name: "File \($0).txt", kind: .file) }
        let browser = BrowserState(items: items)
        browser.selectionMode = .professional
        let frame = NSRect(x: 0, y: 0, width: 720, height: 360)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let table = try #require(descendant(BrowserOutline.self, in: host))
        let header = try #require(table.headerView)
        let menu = try #require(descendant(FileContextMenu.Host.self, in: host))
        let display = try #require(table.source)
        table.scroll(NSPoint(x: 0, y: table.rect(ofRow: 15).minY))
        let point = header.convert(NSPoint(x: 10, y: header.bounds.midY), to: nil)
        let hidden = table.row(at: table.convert(point, from: nil))
        try #require(hidden > 0 && hidden < 70)
        try #require(!table.containsFilePoint(point))
        let first = hidden + 1
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let start = try #require(display.item(at: first + 1))
        let end = try #require(display.item(at: first))
        menu.strokeBrowser = browser
        menu.stroke = SelectionStroke(browser: browser, row: first + 1, item: start)
        try #require(menu.stroke != nil)
        let inside = table.convert(NSPoint(x: 10, y: table.rect(ofRow: first).midY), to: nil)
        try #require(table.containsFilePoint(inside))
        menu.trackStroke(try event(.leftMouseDragged, inside))
        #expect(browser.selectedIDs == [start.id, end.id])
        menu.trackStroke(try event(.leftMouseDragged, point))
        menu.trackStroke(try event(.leftMouseUp, point))
        #expect(browser.selectedIDs == [start.id, end.id])
        #expect(menu.stroke == nil)
    }

    @Test func nativeFitUsesMonospacedFontAndRowSpacing() throws {
        let name = String(repeating: "i", count: 40) + ".txt"
        let browser = BrowserState(items: [BrowserItem(id: "1", name: name, kind: .file)])
        let store = SettingsStore(url: nil)
        try store.update([.fontDesign: .choice("monospaced"), .rowSpacing: .integer(32)])
        let theme = FolioTheme(store.active)
        let frame = NSRect(x: 0, y: 0, width: 720, height: 360)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems)
            .environment(\.folioTheme, theme).environment(\.folioRowMetrics, theme.listRows))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let table = try #require(descendant(BrowserOutline.self, in: host))
        let width = table.outlineView(table, sizeToFitWidthOfColumn: 0)
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let content = (name as NSString).size(withAttributes: [.font: font]).width
        let required = content + theme.listRows.spacing + theme.listRows.fileIconSize + NativeFileTable.horizontalInset
        #expect(width >= required && width <= required + 32)
    }

    @Test func locationTabsReuseTableAndRestoreIndependentRows() async throws {
        let items = (0..<80).map { BrowserItem(id: "\($0)", name: "File \($0).txt", kind: .file) }
        let pane = PaneState(browser: BrowserState(items: items))
        let first = pane.selectedTab
        let second = LocationTab(browser: BrowserState(items: Array(items.dropFirst(22))))
        pane.absorb([second])
        first.browser.select(["21"])
        second.browser.select(["23"])
        let layout = PaneLayout()
        layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: BrowserPaneContent(pane: pane, layout: layout).environment(layout))
        window.contentView = host
        defer { window.contentView = nil }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        }
        try await settle()
        let table = try #require(descendant(BrowserOutline.self, in: host))
        let viewport = try #require(table.source?.viewport)
        viewport.scroll(to: .resource("20"), anchor: .top)
        try await settle()
        try #require(first.scrollAnchor == "20")
        func check(_ tab: LocationTab, count: Int, top: String, selected: String) throws {
            try #require(descendant(BrowserOutline.self, in: host) === table)
            try #require(table.source?.browser === tab.browser)
            #expect(table.numberOfRows == count)
            let firstRow = table.rows(in: table.visibleRect).location
            #expect(table.source?.item(at: firstRow)?.id == top)
            #expect(table.source?.item(at: table.selectedRow)?.id == selected)
        }
        pane.selectTab(second.id)
        try await settle()
        try check(second, count: 58, top: "22", selected: "23")
        pane.selectTab(first.id)
        try await settle()
        try check(first, count: 80, top: "20", selected: "21")
        pane.closeTab(first.id)
        try await settle()
        try check(second, count: 58, top: "22", selected: "23")
    }

    @Test func newlyAttachedTableRestoresAnchorBeforeFirstViewportReport() async throws {
        let items = (0..<60).map { BrowserItem(id: "\($0)", name: "Row \($0).txt", kind: .file) }
        let browser = BrowserState(items: items)
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let table = try #require(descendant(BrowserOutline.self, in: host))
        let viewport = try #require(table.source?.viewport)
        // Reproduce a completed directory read before the table has attached.
        viewport.detach(owner: table)
        browser.scrollAnchor = "25"
        viewport.scroll(to: .resource("25"), anchor: .top)
        #expect(table.rows(in: table.visibleRect).location == 0)
        viewport.attach(table, browser: browser, owner: table)
        #expect(table.rows(in: table.visibleRect).location == 25)
        try await Task.sleep(for: .milliseconds(20))
        #expect(browser.scrollAnchor == "25")
    }

    @Test func groupedFilterTracksVisibleFileWithoutMovingOriginalList() async throws {
        let items = (0..<60).map { BrowserItem(id: "\($0)", name: "Row \($0).txt", kind: .file) }
        let browser = BrowserState(items: items)
        browser.setSingleGroup(.extension(caseSensitive: false))
        browser.scrollAnchor = "5"
        browser.updateFilter("txt")
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let table = try #require(descendant(BrowserOutline.self, in: host))
        let source = try #require(table.source)
        try #require(source.groups != nil)
        source.viewport.scroll(to: .resource("25"), anchor: .top)
        try await Task.sleep(for: .milliseconds(20))
        #expect(browser.visibleScrollAnchor == "25")
        #expect(browser.scrollAnchor == "5")
        browser.updateFilter("")
        #expect(browser.visibleScrollAnchor == "5")
    }

    @Test func eachListOwnsOneTableAndReattachesAfterReplacement() async throws {
        let first = BrowserState()
        let second = BrowserState()
        let frame = NSRect(x: 0, y: 0, width: 900, height: 360)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let content = try #require(window.contentView)
        func host(_ browser: BrowserState, x: CGFloat) -> NSView {
            let host = NSHostingView(rootView: BrowserFileList(browser: browser, items: browser.visibleItems))
            host.frame = NSRect(x: x, y: 0, width: 450, height: 360)
            content.addSubview(host)
            return host
        }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        func check(_ host: NSView) async throws -> BrowserViewport {
            host.layoutSubtreeIfNeeded()
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
                let children = descendants(host)
                let tables = children.compactMap { $0 as? BrowserOutline }
                if let viewport = tables.first?.source?.viewport, let table = viewport.table {
                    #expect(tables.count == 1)
                    #expect(table.isDescendant(of: host))
                    return viewport
                }
            }
            throw CocoaError(.coderValueNotFound)
        }
        let left = host(first, x: 0)
        let right = host(second, x: 450)
        let original = try await check(left)
        let neighbor = try await check(right)
        #expect(original.table !== neighbor.table)
        left.removeFromSuperview()
        #expect(original.table == nil)
        let replacement = host(first, x: 0)
        let next = try await check(replacement)
        #expect(next.table !== neighbor.table)
        #expect(neighbor.table != nil)
        replacement.removeFromSuperview()
        right.removeFromSuperview()
        #expect(next.table == nil)
        #expect(neighbor.table == nil)
    }

    @Test func dismantlingOldBackgroundCannotUnbindNewTable() {
        let viewport = BrowserViewport()
        let browser = BrowserState()
        let old = NSView()
        let new = NSView()
        let table = NSTableView()
        viewport.attach(NSTableView(), browser: browser, owner: old)
        viewport.attach(table, browser: browser, owner: new)
        viewport.detach(owner: old)
        #expect(viewport.table === table)
        viewport.detach(owner: new)
        #expect(viewport.table == nil)
    }
}
#endif
