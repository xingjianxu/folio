import SwiftUI
import Testing
@testable import Folio

@MainActor
struct CommandCenterTests {
    @Test func refreshPreservesNavigationButCannotRetargetFileCommands() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WindowSessionStore(url: root.appending(path: "windows.json"))
        let session = store.open(UUID(), multiple: false) { _ in }
        let spaces = SpaceSwitcher(store: store, session: session)
        let original = session.space
        let studio = SpaceConfiguration(name: "Studio")
        try store.addSpace(studio)
        let context = CommandContext(layout: session.workspace.layout, presentation: CommandPresentation(), spaces: spaces)
        let command = try #require(CommandResult.search("@Studio", in: context).first)
        let submit = context.commandCenterHandler()
        context.browser.select(["notes"])
        submit(.clearSelection)
        #expect(context.browser.selectedIDs == ["notes"])
        submit(command.id)
        #expect(session.space == studio)
        submit(.activateSpace(original.id))
        #expect(session.space == studio)
    }

    @Test func markedTextKeepsNavigationAndConfirmationInTheInputMethod() {
        let editor = NSTextView()
        let field = CommandQueryField.Field()
        var keys: [KeyEquivalent] = []
        field.source = CommandQueryField(text: .constant("")) { keys.append($0) }
        editor.setMarkedText("li", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        let selectors = [#selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
                         #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))]
        for selector in selectors {
            #expect(!field.control(field, textView: editor, doCommandBy: selector))
        }
        #expect(keys.isEmpty)
        editor.unmarkText()
        for selector in selectors {
            #expect(field.control(field, textView: editor, doCommandBy: selector))
        }
        #expect(keys == [.upArrow, .downArrow, .return, .escape])
    }

    @Test func groupedResultsKeepCommandOrderAndDistinguishFullSearch() {
        let files = CommandResult.search("Photo", in: BrowserState())
        #expect(files.map(\.section) == [.files, .files])
        #expect(files.map { $0.item?.name } == ["Photo 2.jpg", "Photo 10.jpg"])
        #expect(files.first?.section.action == "选中")
        let command = BrowserCommand.fullSearch("").result(in: nil)
        let search = BrowserCommand.fullSearch("Photo").result(in: nil)
        #expect(command.section == .commands)
        #expect(search.section == .search)
        #expect(search.section.action == "搜索")
        let rows = files + [command, search]
        #expect(CommandCenterLayout.height(for: rows) == CommandCenterLayout.height(for: files)
                + 2 * CommandCenterLayout.row + CommandCenterLayout.heading + CommandCenterLayout.separator)
    }

    @Test func panelFitsSecondaryDisplaysAndResizesDownward() {
        let many = CommandResult.search(">", in: BrowserState())
        let full = CommandCenterLayout.height(for: many)
        #expect(many.count > 8)
        #expect(full == CommandCenterLayout.height(for: Array(many.prefix(8))))
        for screen in [CGRect(x: -1440, y: 50, width: 1440, height: 850),
                       CGRect(x: 1980, y: -768, width: 1024, height: 740),
                       CGRect(x: 0, y: 0, width: 520, height: 390)] {
            let frame = CommandCenterLayout.frame(height: full, screen: screen)
            let empty = CommandCenterLayout.frame(height: CommandCenterLayout.height(for: []), screen: screen)
            #expect(screen.contains(frame))
            #expect(frame.width == min(660, screen.width - 32))
            #expect(frame.midX == screen.midX)
            #expect(frame.midY >= screen.midY)
            #expect(frame.maxY == empty.maxY)
            #expect(frame.minY < empty.minY)
        }
    }

    @Test func availabilityFollowsCurrentPaneHistoryAndDirectory() throws {
        let layout = PaneLayout()
        let left = layout.activePane.browser
        left.navigate(to: SampleDirectorySource.cover)
        layout.toggleSplit()
        let right = layout.activePane.browser
        let rightCommands = CommandResult.search(">", in: right).map(\.id)
        #expect(rightCommands.prefix(3) == [.reverseSort, .selectAll, .showSortGroupPanel])
        #expect(rightCommands.contains(.selection(.invert)))
        #expect(rightCommands.contains(.groupBy(.extension)))
        layout.swapDirection()
        let commands = CommandResult.search(">", in: layout.activePane.browser)
        #expect(commands.prefix(5).map(\.id) == [.back, .reverseSort, .parent, .selectAll, .showSortGroupPanel])
        #expect(commands.contains { $0.id == .selection(.invert) })
        try #require(commands.first).perform(in: left)
        #expect(left.currentLocation == SampleDirectorySource.root)
        try #require(CommandResult.search("> 前进", in: left).first).perform(in: left)
        #expect(left.currentLocation == SampleDirectorySource.cover)
        try #require(CommandResult.search("排序", in: left).first).perform(in: left)
        #expect(!left.isAscending)
        #expect(right.isAscending)
        let failed = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.unreadable)
        #expect(CommandResult.search("", in: failed).isEmpty)
    }

    @Test func onlyVisibleFilesAndBuiltInActionsCanRun() throws {
        let browser = BrowserState()
        let files = CommandResult.search("photo", in: browser)
        #expect(files.map(\.id) == [.select("photo-2"), .select("photo-10")])
        try #require(files.last).perform(in: browser)
        #expect(browser.selectedIDs == ["photo-10"])
        browser.updateFilter("notes")
        #expect(CommandResult.search("photo", in: browser).isEmpty)
        #expect(CommandResult.search(">notes", in: browser).isEmpty)
        let sortMatches = CommandResult.search("  > 排序 ", in: browser).map(\.id)
        #expect(sortMatches.first == .reverseSort)
        #expect(sortMatches.contains(.showSortGroupPanel))
        for query in ["!echo test", ">open .", ">排序 ; echo", "unknown"] {
            #expect(CommandResult.search(query, in: browser).isEmpty)
        }
    }

    @Test(arguments: [BrowserCommandFocus.text, .terminal])
    func focusOwnsInputAndSuppressesFileCommands(focus: BrowserCommandFocus) {
        let layout = PaneLayout()
        let browser = layout.activePane.browser
        browser.navigate(to: SampleDirectorySource.album)
        browser.select(["travel-photo"])
        let presentation = CommandPresentation()
        let context = CommandContext(layout: layout, presentation: presentation, focus: focus)
        #expect(CommandResult.search("Project", in: context).isEmpty)
        #expect(CommandResult.search(">", in: context).isEmpty)
        for action in [BrowserCommand.back, .parent, .reverseSort, .selectAll, .clearSelection,
                       .toggleSplit, .commandCenter, .select("album-project")] {
            #expect(!action.isAvailable(in: context))
            action.perform(in: context)
        }
        #expect(!presentation.showsCenter)
        #expect(layout.right == nil)
        #expect(browser.selectedIDs == ["travel-photo"])
        #expect(browser.isAscending)
        #expect(browser.currentLocation == SampleDirectorySource.album)
    }

    @Test func stalePaneOrTabCannotRetargetAnAction() {
        let layout = PaneLayout()
        let first = layout.activePane.browser
        let presentation = CommandPresentation()
        let initial = CommandContext(layout: layout, presentation: presentation)
        BrowserCommand.toggleSplit.perform(in: initial)
        let second = layout.activePane.browser
        BrowserCommand.reverseSort.perform(in: initial)
        #expect(first.isAscending && second.isAscending)
        let split = CommandContext(layout: layout, presentation: presentation)
        let tab = layout.activePane.addTab()
        BrowserCommand.selectAll.perform(in: split)
        #expect(second.selectedIDs.isEmpty && tab.browser.selectedIDs.isEmpty)
        let changed = CommandContext(layout: layout, presentation: presentation)
        layout.swapDirection()
        BrowserCommand.toggleSplit.perform(in: changed)
        #expect(layout.right != nil)
    }

    @Test func selectionRespectsFilteringAndCommandScope() throws {
        let layout = PaneLayout()
        let left = layout.activePane.browser
        left.select(["notes"])
        layout.toggleSplit()
        let context = CommandContext(layout: layout, presentation: CommandPresentation())
        let right = context.browser
        right.updateFilter("photo")
        let result = try #require(CommandResult.search(">全选", in: context).first)
        #expect(result.id == .selectAll)
        result.id.perform(in: context)
        #expect(right.selectedIDs == ["photo-10", "photo-2"])
        #expect(left.selectedIDs == ["notes"])
        BrowserCommand.clearSelection.perform(in: context)
        #expect(right.selectedIDs.isEmpty)
        #expect(!BrowserCommand.clearSelection.isAvailable(in: context))
        #expect(left.selectedIDs == ["notes"])
        #expect(!BrowserCommand.transfer(.copy).isAvailable(in: context))
        #expect(!BrowserCommand.transfer(.move).isAvailable(in: context))
    }

    @Test func selectAllCannotSilentlySelectOnlyCachedPages() async {
        struct PartialDirectory: DirectoryClient {
            func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
                var window = DirectoryWindow(version: 1, total: 1000, query: query, initialRow: 0)
                try window.insert(SampleDirectorySource.rootItems, at: 0, keeping: [0])
                return BrowserDirectory(location: SampleDirectorySource.root, name: "Paged",
                                        items: window.items, window: window)
            }
        }

        let browser = BrowserState(client: PartialDirectory())
        await browser.loadPending()
        browser.select(["notes"])
        #expect(browser.selectedIDs == ["notes"])
        #expect(CommandResult.search(">全选", in: browser).isEmpty)
        BrowserCommand.selectAll.perform(in: CommandContext(browser: browser))
        #expect(browser.selectedIDs == ["notes"])
    }

    @Test func sortGroupAndQueryCommandsOperateOnlyOnActiveBrowser() throws {
        let layout = PaneLayout()
        let left = layout.activePane.browser
        layout.toggleSplit()
        let context = CommandContext(layout: layout, presentation: CommandPresentation())
        let right = context.browser

        try #require(CommandResult.search("> 列排序与分组面板", in: context).first).perform(in: right)
        #expect(right.showsSortGroupPanel)
        #expect(!left.showsSortGroupPanel)

        try #require(CommandResult.search("> 按扩展名分组", in: context).first).perform(in: right)
        #expect(right.groupSpec.levels.first?.key == .extension(caseSensitive: false))
        #expect(!left.groupSpec.isGrouped)

        try #require(CommandResult.search("> 折叠全部分组", in: context).first).perform(in: right)
        #expect(!right.collapsedGroupPaths.isEmpty)

        try #require(CommandResult.search("> 展开全部分组", in: context).first).perform(in: right)
        #expect(right.collapsedGroupPaths.isEmpty)

        try #require(CommandResult.search("> 取消分组", in: context).first).perform(in: right)
        #expect(!right.groupSpec.isGrouped)

        try #require(CommandResult.search("> 切换显示隐藏项目", in: context).first).perform(in: right)
        #expect(right.showsHiddenItems)
        #expect(!left.showsHiddenItems)

        try #require(CommandResult.search("> 切换快速定位", in: context).first).perform(in: right)
        #expect(right.isQuickFind)
        #expect(!left.isQuickFind)
    }
}
