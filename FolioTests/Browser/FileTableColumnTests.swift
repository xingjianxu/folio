#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct FileTableColumnTests {
    private func layout(_ browser: BrowserState, width: CGFloat, split: Bool = false,
                        store: SavedViewStore = .shared) -> FileTableLayout {
        let enabled = browser.isArchiveListing ? browser.archiveListColumns : browser.viewConfiguration.listColumns
        let plan = BrowserListLayout(width: width, columns: enabled, split: split, automatic: browser.listLayout == nil,
                                     flat: browser.flatOptions != nil, separatesFocus: browser.selectionMode.separatesFocus,
                                     horizontalOffset: 0)
        return FileTableLayout(browser: browser, plan: plan, enabled: enabled, store: store)
    }

    @Test func columnChoicesPreserveWidthsSortingAndIndependentViews() throws {
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let store = SavedViewStore(defaults: nil)
        let views = try #require(BrowserViews(browser: browser, store: store))
        func current() -> FileTableLayout { layout(browser, width: 320, split: true, store: store) }
        let size = FileListColumn(.standard(.size), width: 118)
        let modified = FileListColumn(.standard(.modified), width: 180)
        let start = current()
        #expect(throws: SavedViewStore.Problem.invalidSource) { try start.toggle(.name, in: browser) }
        #expect(throws: SavedViewStore.Problem.invalidSource) { try start.save(Array(start.columns.dropLast()), in: browser) }
        try start.toggle(.file(.standard(.kind)), in: browser)
        #expect(browser.listLayout?.map(\.id) == [size.id, modified.id])
        try views.setListLayout([modified, size], viewID: nil, nameWidth: 270)
        try views.saveAs("审阅")
        let named = try #require(views.active)
        browser.updateFilter("Photo")
        browser.sortByColumn(.size, defaultDirection: .desc)
        let sort = browser.sortSpec
        try current().toggle(.file(size.id), in: browser)
        #expect(browser.listLayout == [modified] && browser.listNameWidth == 270)
        try current().toggle(.file(size.id), in: browser)
        #expect(browser.listLayout == [FileListColumn(size.id), modified])
        #expect(browser.sortSpec == sort && browser.filterQuery == "Photo")
        #expect(views.active?.configuration.filter == named.configuration.filter)
        #expect(views.active?.configuration.sort == named.configuration.sort)
        try current().toggle(.file(size.id), in: browser)
        try current().toggle(.file(modified.id), in: browser)
        #expect(current().columns == [FileTableColumn(.name, 270)])
        #expect(views.active?.configuration.listLayout == [])
        let old = current()
        try views.select(nil)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try old.reset(in: browser) }
        #expect(browser.listLayout == [modified, size])
        try current().reset(in: browser)
        #expect(browser.listLayout == nil && browser.listNameWidth == nil)
        #expect(current().columns == start.columns)
        try views.select(named.id)
        #expect(browser.listLayout == [])
    }

    @Test func attributeChoicesRespectIdentityAndArchiveScope() throws {
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let store = SavedViewStore(defaults: nil)
        let field = AttributeDefinitionRecord(id: "score", fieldKey: "score", label: "评分", valueType: .rating)
        let score = FileTableColumn.Field.file(.attribute(field.id))
        let packed = FileTableColumn.Field.file(.archive(.packed))
        func current() -> FileTableLayout { layout(browser, width: 600, store: store) }
        #expect(throws: SavedViewStore.Problem.invalidSource) { try current().toggle(packed, in: browser) }
        #expect(throws: SavedViewStore.Problem.invalidSource) { try current().toggle(score, in: browser) }
        try current().toggle(score, in: browser, fields: [field])
        #expect(current().columns[1].field == score)
        let archive = BrowserState(archiveOwner: browser)
        archive.inheritArchiveColumns(from: browser)
        let inherited = layout(archive, width: 400)
        #expect(!inherited.supportsAttributes)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try inherited.toggle(score, in: archive, fields: [field]) }
        try inherited.toggle(packed, in: archive)
        #expect(layout(archive, width: 400).columns[1].field == packed)
        try layout(archive, width: 400).reset(in: archive)
        #expect(archive.listLayout == nil && archive.listNameWidth == nil)
        #expect(current().columns[1].field == score)
        try current().toggle(score, in: browser)
        #expect(current().columns.allSatisfy { $0.field != score })
    }

    @Test func automaticColumnsAdaptToThePaneAndManualWidthsCanOverflow() {
        let browser = BrowserState(items: [])
        let enabled = browser.viewConfiguration.listColumns
        let split = layout(browser, width: 420, split: true).columns
        #expect(split.map(\.field) == [.name, .file(.standard(.size)), .file(.standard(.kind)), .file(.standard(.modified))])
        #expect(split.prefix(2).reduce(0) { $0 + $1.width } == 420)

        let single = layout(browser, width: 420).columns
        #expect(single.compactMap(\.fileColumn) == enabled)
        #expect(single.prefix(3).reduce(0) { $0 + $1.width } == 420)
        let wide = layout(browser, width: 750).columns
        #expect(wide.compactMap(\.fileColumn) == enabled)
        #expect(wide.reduce(0) { $0 + $1.width } == 750)

        browser.listLayout = enabled
        browser.listNameWidth = 240
        let narrow = layout(browser, width: 300, split: true).columns
        #expect(narrow.first == FileTableColumn(.name, 240))
        #expect(narrow.compactMap(\.fileColumn) == enabled)
        #expect(narrow.reduce(0) { $0 + $1.width } > 300)
    }

    @Test func automaticSplitDefersWithoutHidingThenKeepsManualWidths() throws {
        let owner = BrowserState(items: [])
        let browser = BrowserState(archiveOwner: owner)
        let small = layout(browser, width: 420, split: true)
        #expect(small.columns.prefix(2).map(\.field) == [.name, .file(.standard(.size))])
        #expect(small.columns.prefix(2).reduce(0) { $0 + $1.width } == 420)
        #expect(small.columns.suffix(3).compactMap(\.fileColumn) == ArchiveColumn.columns)
        let wide = layout(browser, width: 960)
        #expect(small.columns.count == wide.columns.count)
        #expect(wide.columns.compactMap(\.fileColumn) == browser.archiveListColumns)
        #expect(wide.columns.reduce(0) { $0 + $1.width } == 960)
        var resized = small.columns
        resized[0].width += 40
        resized.swapAt(1, 2)
        try small.save(resized, in: browser)
        #expect(layout(browser, width: 960).columns == resized)
        #expect(layout(browser, width: 230).columns == resized)
        #expect(owner.listLayout == nil && owner.listNameWidth == nil)
        resized.swapAt(0, 1)
        #expect(throws: SavedViewStore.Problem.invalidSource) { try small.save(resized, in: browser) }
        browser.listLayout = nil
        browser.listNameWidth = nil
        #expect(layout(browser, width: 960).columns == wide.columns)
    }

    @Test func nameWidthsSurviveReloadAndRejectedWritesPreserveLastLayout() throws {
        let suite = "NativeColumns." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedViewStore(defaults: defaults)
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        let views = try #require(BrowserViews(browser: browser, store: store))
        let size = FileListColumn(.standard(.size), width: 125)
        browser.updateFilter("Photo")
        try views.setListLayout([size], viewID: nil, nameWidth: 260)
        #expect(store.standardView(for: views.source)?.filter.text == "")
        #expect(browser.filterQuery == "Photo")
        try views.saveAs("精选")
        let id = try #require(browser.namedViewID)
        browser.updateFilter("Notes")
        try views.setListLayout([], viewID: id, nameWidth: 300)
        let fresh = SavedViewStore(defaults: defaults)
        #expect(fresh.standardView(for: views.source)?.listNameWidth == 260)
        #expect(fresh.namedViews(for: views.source).first?.configuration.listNameWidth == 300)
        #expect(fresh.namedViews(for: views.source).first?.configuration.filter.text == "Photo")
        try views.select(nil)
        #expect(layout(browser, width: 900).columns == [FileTableColumn(.name, 260), FileTableColumn(.file(size.id), 125)])
        defaults.set(Data("unreadable".utf8), forKey: "FolioSavedViews.v1")
        let broken = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: defaults)))
        #expect(throws: SavedViewStore.Problem.unreadable) { try broken.setListLayout([], viewID: nil, nameWidth: 180) }
        #expect(browser.listLayout == [size] && browser.listNameWidth == 260)
        try views.setListLayout(nil, viewID: nil)
        #expect(browser.listLayout == nil && browser.listNameWidth == nil)
        let old = layout(browser, width: 740)
        try #require(browser.navigate(to: SampleDirectorySource.empty))
        #expect(throws: SavedViewStore.Problem.invalidSource) { try old.save(old.columns, in: browser) }
    }

    @Test func staleWindowCannotOverwriteAnotherWindowsColumns() throws {
        let store = SavedViewStore(defaults: nil)
        let first = BrowserState(items: SampleDirectorySource.rootItems)
        let second = BrowserState(items: SampleDirectorySource.rootItems)
        let writer = try #require(BrowserViews(browser: first, store: store))
        let reader = try #require(BrowserViews(browser: second, store: store))
        try writer.saveAs("交接")
        let id = try #require(first.namedViewID)
        try reader.select(id)
        let columns = [FileListColumn(.attribute("project"))] + first.viewConfiguration.listColumns
        try writer.setListLayout(columns, viewID: id, nameWidth: 260)
        #expect(throws: SavedViewStore.Problem.staleColumns) {
            try reader.setListLayout(second.viewConfiguration.listColumns, viewID: id, nameWidth: 300)
        }
        #expect(reader.active?.configuration.listLayout == columns)
        #expect(second.listLayout == nil && second.listNameWidth == nil)
        try reader.select(id)
        try writer.setListLayout(columns, viewID: id, nameWidth: 340)
        #expect(throws: SavedViewStore.Problem.staleColumns) { try reader.setListLayout(nil, viewID: id) }
        #expect(second.listNameWidth == 260 && reader.active?.configuration.listNameWidth == 340)
        try reader.select(id)
        try reader.setListLayout(columns, viewID: id, nameWidth: 400)
        #expect(writer.active?.configuration.listNameWidth == 400)
    }

    @Test func nativeTableHasIndependentColumnsAndKeepsNameFirstWhenEmpty() throws {
        let browser = BrowserState(items: [])
        let plan = layout(browser, width: 420, split: true)
        let display = NativeFileTable(browser: browser, viewport: BrowserViewport(), listing: browser.listing,
                                      items: [], groups: nil, outline: nil, label: "文件列表",
                                      metrics: .init(rowHeight: 20, spacing: 0), columns: plan) { _ in AnyView(EmptyView()) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: display.environment(SidebarGitBadges()))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let table = try #require(display.viewport.table as? BrowserOutline)
        #expect(table.headerView is FileTableHeader)
        #expect(table.numberOfRows == 0)
        #expect(table.numberOfColumns == 4)
        let menu = try #require(table.columnMenu())
        #expect(menu.item(withTitle: "名称")?.isEnabled == false)
        for title in ["名称", "类型", "大小", "修改时间"] {
            #expect(menu.item(withTitle: title)?.state == .on)
        }
        #expect(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
        #expect(menu.item(withTitle: "属性列")?.submenu?.items.first?.isEnabled == false)
        #expect(table.hasColumnOverflow)
        let scroll = try #require(table.enclosingScrollView)
        let header = try #require(table.headerView?.superview as? NSClipView)
        scroll.contentView.scroll(to: NSPoint(x: 80, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.minX == 80)
        #expect(header.bounds.minX == scroll.contentView.bounds.minX)
        #expect(table.outlineTableColumn === table.tableColumns.first)
        #expect(table.outlineView(table, shouldReorderColumn: 1, toColumn: -1))
        #expect(table.outlineView(table, shouldReorderColumn: 1, toColumn: 2))
        #expect(!table.outlineView(table, shouldReorderColumn: 0, toColumn: -1))
        #expect(!table.outlineView(table, shouldReorderColumn: 0, toColumn: 1))
        #expect(!table.outlineView(table, shouldReorderColumn: 2, toColumn: 0))
        let original = table.displayedColumns
        #expect(original == plan.columns)
        table.tableColumns[0].width += 40
        #expect(table.displayedColumns[0].width == original[0].width + 40)
        #expect(table.displayedColumns.dropFirst() == original.dropFirst())
        #expect(table.outlineView(table, sizeToFitWidthOfColumn: 0) >= CGFloat(FileListColumn.nameWidths.lowerBound))
    }

    @Test func menuKeepsMissingFieldsRemovableAndReportsRejectedChanges() throws {
        let suite = "ColumnMenu." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("unreadable".utf8), forKey: "FolioSavedViews.v1")
        let store = SavedViewStore(defaults: defaults)
        let browser = BrowserState(items: [])
        let missing = FileListColumn(.attribute("missing"))
        browser.listLayout = [missing]
        var failure: String?
        let display = NativeFileTable(browser: browser, viewport: BrowserViewport(), listing: browser.listing,
                                      items: [], groups: nil, outline: nil, label: "文件列表",
                                      metrics: .init(rowHeight: 20, spacing: 0),
                                      columns: layout(browser, width: 480, store: store),
                                      columnError: { failure = $0 }) { _ in AnyView(EmptyView()) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: display.environment(SidebarGitBadges()))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let table = try #require(display.viewport.table as? BrowserOutline)
        let menu = try #require(table.columnMenu())
        #expect(menu.item(withTitle: "大小")?.state == .off)
        let submenu = try #require(menu.item(withTitle: "属性列")?.submenu)
        let choice = try #require(submenu.item(withTitle: "属性不可用"))
        #expect(choice.isEnabled && choice.state == .on && choice.keyEquivalent.isEmpty)
        submenu.performActionForItem(at: submenu.index(of: choice))
        #expect(failure == SavedViewStore.Problem.unreadable.localizedDescription)
        #expect(browser.listLayout == [missing] && browser.listNameWidth == nil)
        try #require(browser.navigate(to: SampleDirectorySource.empty))
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "大小"))
        #expect(failure == SavedViewStore.Problem.invalidSource.localizedDescription)
        #expect(browser.listLayout == nil)
    }

    @Test func flatAndRecentAdjustmentsEndWithTheirOwnSession() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, folder in
            let context = try #require(browser.localFiles?.context)
            let original = try #require(browser.currentLocation)
            let size = FileListColumn(.standard(.size), width: 112)
            browser.listLayout = [size]
            browser.listNameWidth = 350
            browser.showFlat(FlatOptions())
            await browser.loadPending()
            // The origin stays visible. Size and modification date move into
            // the viewport as it widens, without dropping the deferred columns.
            for (width, visible) in [(519, 2), (520, 3), (839, 3), (840, 4)] {
                let columns = layout(browser, width: CGFloat(width)).columns
                #expect(columns.map(\.field) == [.name, .origin, .file(.standard(.size)), .file(.standard(.modified))])
                #expect(columns.prefix(visible).reduce(0) { $0 + $1.width } == width)
            }
            let flat = layout(browser, width: 720)
            var edited = flat.columns
            edited[0].width = 240
            edited.swapAt(1, 2)
            try flat.save(edited, in: browser)
            #expect(layout(browser, width: 420).columns == edited)
            try layout(browser, width: 420).toggle(.origin, in: browser)
            let hidden = layout(browser, width: 420)
            #expect(!hidden.supportsAttributes && hidden.columns == edited.filter { $0.field != .origin })
            try hidden.toggle(.origin, in: browser)
            #expect(layout(browser, width: 420).columns[1] == FileTableColumn(.origin, 180))
            browser.closeFlat()
            await browser.loadPending()
            #expect(browser.temporaryColumns == nil)
            #expect(browser.listLayout == [size] && browser.listNameWidth == 350)

            let file = RecentFile(url: folder.appending(path: "A.txt"), opened: .now)
            context.recentFiles = RecentFiles { SpotlightRecentFiles.Results { $0.yield([file]) } }
            browser.navigate(to: .recentFiles(source: context.source))
            await browser.loadPending()
            let recent = layout(browser, width: 720)
            #expect(recent.columns.map(\.field) == [.name, .folder, .opened, .file(.standard(.size))])
            #expect(!recent.sortable && recent.direction == .desc)
            var reordered = recent.columns
            reordered.swapAt(1, 2)
            try recent.save(reordered, in: browser)
            #expect(layout(browser, width: 320).columns == reordered)
            try layout(browser, width: 320).toggle(.opened, in: browser)
            #expect(layout(browser, width: 320).columns == reordered.filter { $0.field != .opened })
            try layout(browser, width: 320).reset(in: browser)
            #expect(layout(browser, width: 720).columns == recent.columns)
            try layout(browser, width: 720).toggle(.folder, in: browser)
            #expect(browser.listLayout == nil && browser.listNameWidth == nil)
            browser.navigate(to: original)
            await browser.loadPending()
            #expect(browser.temporaryColumns == nil)
        }
    }

    @Test func overflowOwnsGestureThroughEdgesAndMomentum() {
        var pointer = PointerScroll()
        #expect(pointer.usesColumns(overflow: true, phase: .changed, momentum: []) == true)
        #expect(pointer.usesColumns(overflow: false, phase: .changed, momentum: []) == true)
        #expect(pointer.usesColumns(overflow: false, phase: .began, momentum: []) == false)
        #expect(pointer.usesColumns(overflow: true, phase: .began, momentum: []) == true)
        #expect(pointer.usesColumns(overflow: false, phase: .changed, momentum: []) == true)
        #expect(pointer.usesColumns(overflow: false, phase: .ended, momentum: []) == true)
        #expect(pointer.usesColumns(overflow: false, phase: [], momentum: .changed) == true)
        #expect(pointer.usesColumns(overflow: false, phase: .began, momentum: []) == false)
        #expect(pointer.step(x: 75, y: 0, phase: .began, momentum: [], horizontalOnly: true) == -1)
        #expect(pointer.step(x: 80, y: 0, phase: .changed, momentum: [], horizontalOnly: true) == nil)
    }
}
#endif
