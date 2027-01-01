import AppKit
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct MenuShortcutTests {
    private func context(_ browser: BrowserState) -> CommandContext {
        let session = WindowSession()
        let layout = session.workspace.layout
        let pane = PaneState(browser: browser)
        layout.restore(.leaf(.browser(pane)), active: pane.id, target: nil)
        var context = CommandContext(layout: layout, presentation: CommandPresentation())
        context.window = ShortcutWindow(session: session, favorites: FavoritePresentation()) { _ in
            Issue.record("Looking up shortcuts must not run commands")
        }
        return context
    }

    private func menu(_ item: BrowserItem?, in context: CommandContext,
                      profile: SettingsProfile = SettingsProfile(), focused: Bool = true) throws -> NSMenu {
        let target = try #require(ContextMenuTarget(browser: context.browser, item: item, layout: context.layout,
                                                    presentation: context.presentation))
        return FileMenu(target: target, preview: { _ in }, shortcuts: MenuShortcuts(context: context, profile: profile),
                        listHasFocus: focused).makeMenu(settings: .init())
    }

    @Test func refreshShortcutAndBlankMenuReloadOnlyTheirOwnPane() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, root in
            let context = context(browser)
            let item = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            browser.select([item.id])
            let refresh = try #require(menu(nil, in: context).item(withTitle: "刷新"))
            #expect(refresh.isEnabled && refresh.keyEquivalent == "r" && refresh.keyEquivalentModifierMask == .command)
            #expect(try menu(item, in: context).item(withTitle: "刷新") == nil)

            let command = BrowserCommand.refresh
            let remapped = ShortcutBinding(command, [.init("j", modifiers: [.option, .command])])
            var profile = SettingsProfile()
            try profile.set(.shortcuts(.init(rows: [remapped])), for: .shortcuts)
            let rebound = try #require(menu(nil, in: context, profile: profile).item(withTitle: "刷新"))
            #expect(rebound.keyEquivalent == "j" && rebound.keyEquivalentModifierMask == [.option, .command])
            try profile.set(.flag(false), for: .menuShortcuts)
            #expect(try menu(nil, in: context, profile: profile).item(withTitle: "刷新")?.keyEquivalent == "")
            #expect(profile.shortcut(for: command) == remapped.keys.first)

            let resolver = ShortcutResolver(profile: .init(), occupied: [])
            try Data().write(to: root.appending(path: "Keyboard.txt"))
            #expect(!browser.visibleItems.contains { $0.name == "Keyboard.txt" })
            try #require(resolver.handle(.init("r"), in: context))
            let loading = try #require(menu(nil, in: context).item(withTitle: "刷新"))
            #expect(!loading.isEnabled && loading.keyEquivalent == "")
            await browser.loadPending()
            #expect(browser.visibleItems.contains { $0.name == "Keyboard.txt" })
            #expect(browser.selectedIDs == [item.id])

            let layout = try #require(context.layout)
            let presentation = try #require(context.presentation)
            let second = LocationTab(browser: BrowserState(locationTabOf: browser))
            try #require(layout.split(layout.activePane, along: .horizontal, tab: second) != nil)
            let active = CommandContext(layout: layout, presentation: presentation)
            await active.browser.loadPending()
            try #require(active.browser === second.browser && active.browser.currentLocation == browser.currentLocation)
            #expect(active.browser.visibleItems.contains { $0.name == "Keyboard.txt" })
            let target = try #require(ContextMenuTarget(browser: browser, item: nil, layout: layout, presentation: presentation))
            let shortcuts = try #require(MenuShortcuts(context: active, profile: .init(), occupied: []))
            let inactive = FileMenu(target: target, preview: nil, shortcuts: shortcuts).makeMenu(settings: .init())
            let index = try #require(inactive.items.firstIndex { $0.title == "刷新" })
            #expect(inactive.items[index].isEnabled && inactive.items[index].keyEquivalent == "")
            try Data().write(to: root.appending(path: "Menu.txt"))
            inactive.performActionForItem(at: index)
            #expect(browser.requestID != nil && active.browser.requestID == nil)
            await browser.loadPending()
            #expect(browser.visibleItems.contains { $0.name == "Menu.txt" })
            #expect(!active.browser.visibleItems.contains { $0.name == "Menu.txt" })
            #expect(layout.activePane.browser === active.browser && browser.selectedIDs == [item.id])
        }
    }

    @Test func clipboardCreationHintsFollowWritableDirectoryAndCurrentBinding() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, _ in
            let context = context(browser)
            let command = BrowserCommand.name(.newClipboardFile)
            let title = "从剪贴板新建文件…"
            let item = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            browser.select([item.id])
            #expect(CommandResult.search(">剪贴板", in: context).contains { $0.id == command })
            let blank = try #require(menu(nil, in: context).item(withTitle: title))
            #expect(blank.isEnabled && blank.keyEquivalent == "n")
            #expect(blank.keyEquivalentModifierMask == [.control, .command])
            #expect(try menu(item, in: context).item(withTitle: title) == nil)
            var profile = SettingsProfile()
            let changed = ShortcutBinding(command, [.init("j")])
            try profile.set(.shortcuts(.init(rows: [changed])), for: .shortcuts)
            #expect(try menu(nil, in: context, profile: profile).item(withTitle: title)?.keyEquivalent == "j")
            try profile.set(.flag(false), for: .menuShortcuts)
            #expect(try menu(nil, in: context, profile: profile).item(withTitle: title)?.keyEquivalent == "")
            #expect(profile.shortcut(for: command) == changed.keys.first)
            let layout = try #require(context.layout)
            layout.toggleSplit()
            try #require(layout.activePane.browser !== browser)
            let active = CommandContext(layout: layout, presentation: CommandPresentation())
            let target = try #require(ContextMenuTarget(browser: browser, item: nil, layout: layout, presentation: nil))
            let inactive = FileMenu(target: target, preview: nil, shortcuts: MenuShortcuts(context: active, profile: .init()))
            #expect(inactive.makeMenu(settings: .init()).item(withTitle: title)?.keyEquivalent == "")
            #expect(browser.nameEdit == nil)
        }
    }

    @Test func selectedAndUnselectedRowsReflectTheKeyboardSelection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let context = context(browser)
            let a = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let b = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.select([a.id])
            let selected = try menu(a, in: context)
            let rename = try #require(selected.item(withTitle: "重命名…"))
            #expect(rename.keyEquivalent == "\u{F705}" && rename.keyEquivalentModifierMask.isEmpty)
            #expect(selected.item(withTitle: "快速查看")?.keyEquivalent == " ")
            #expect(selected.item(withTitle: "打开")?.keyEquivalent == "o")
            let deletion = try #require(selected.items.first { $0.title.hasSuffix("（⌘⌫）") })
            #expect(deletion.keyEquivalent.isEmpty && deletion.keyEquivalentModifierMask.isEmpty)
            let permanent = try #require(selected.item(withTitle: "永久删除…（⇧⌘⌫）"))
            #expect(permanent.isAlternate && permanent.keyEquivalentModifierMask == .shift)
            let path = try #require(selected.item(withTitle: "复制为")?.submenu?.item(withTitle: "完整路径"))
            #expect(path.keyEquivalent == "c" && path.keyEquivalentModifierMask == [.option, .command])
            let alternate = try #require(selected.items.first(where: { $0.isAlternate }))
            #expect(alternate.keyEquivalentModifierMask == .option)
            #expect(alternate.title.contains("⌥⌘C"))
            let outside = try menu(b, in: context)
            #expect(outside.items.allSatisfy { $0.keyEquivalent.isEmpty })
            #expect(outside.item(withTitle: "复制为")?.submenu?.item(withTitle: "完整路径")?.keyEquivalent == "")
            #expect(outside.item(withTitle: "复制完整路径")?.isAlternate == true)
            #expect(browser.selectedIDs == [a.id] && browser.nameEdit == nil)
            browser.select([a.id, b.id])
            let multiple = try menu(b, in: context)
            #expect(multiple.item(withTitle: "重命名…")?.keyEquivalent == "")
            #expect(multiple.item(withTitle: "打开")?.keyEquivalent == "o")
            #expect(try menu(nil, in: context).item(withTitle: "新建文件夹…")?.keyEquivalent == "")
            browser.select([])
            let blank = try menu(nil, in: context)
            #expect(blank.item(withTitle: "新建文件夹…")?.keyEquivalent == "n")
            #expect(blank.item(withTitle: "复制完整路径")?.keyEquivalent == "")
        }
    }

    @Test func permanentDeleteHintFollowsCustomShortcutTargetAndSettings() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let context = context(browser)
            let a = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let b = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.select([a.id])
            var profile = SettingsProfile()
            let keys = try #require(ShortcutNotation.parse("⌃⌘⌫"))
            let shortcut = ShortcutBinding(.permanentDelete, keys)
            let collision = ShortcutBinding(.reverseSort, try #require(ShortcutNotation.parse("⇧⌘⌫")))

            try profile.set(.shortcuts(.init(rows: ShortcutPreset.defaults + [collision])), for: .shortcuts)
            let occupied = try menu(a, in: context, profile: profile).items.first { $0.isAlternate && $0.title.hasPrefix("永久删除") }
            #expect(occupied?.title == "永久删除…")
            try profile.set(.shortcuts(.init(rows: ShortcutPreset.defaults + [shortcut])), for: .shortcuts)
            #expect(try menu(a, in: context, profile: profile).item(withTitle: "永久删除…（⌃⌘⌫）")?.isAlternate == true)
            #expect(try menu(b, in: context, profile: profile).item(withTitle: "永久删除…（⌃⌘⌫）") == nil)
            try profile.set(.flag(false), for: .menuShortcuts)
            #expect(try menu(a, in: context, profile: profile).item(withTitle: "永久删除…（⌃⌘⌫）") == nil)
            #expect(try menu(a, in: context, profile: profile).items.contains { $0.isAlternate && $0.title == "永久删除…" })

            try profile.set(.flag(true), for: .menuShortcuts)
            let layout = try #require(context.layout)
            layout.toggleSplit()
            try #require(layout.activePane.browser !== browser)
            let active = CommandContext(layout: layout, presentation: CommandPresentation())
            let target = try #require(ContextMenuTarget(browser: browser, item: a, layout: layout, presentation: nil))
            let inactive = FileMenu(target: target, preview: nil, shortcuts: MenuShortcuts(context: active, profile: profile))
            #expect(inactive.makeMenu(settings: .init()).item(withTitle: "永久删除…（⌃⌘⌫）") == nil)
        }
    }

    @Test func previewAndOpenDistinguishCheckedRowsFromKeyboardFocus() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let context = context(browser)
            let a = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let b = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.selectionMode = .professional
            browser.focusRow(a.id)
            browser.toggleFocusedSelection()
            browser.focusRow(b.id)
            let checked = try menu(a, in: context)
            #expect(checked.item(withTitle: "重命名…")?.keyEquivalent == "")
            #expect(checked.item(withTitle: "打开")?.keyEquivalent == "")
            let preview = try #require(checked.item(withTitle: "快速查看"))
            #expect(preview.keyEquivalent == "y" && preview.keyEquivalentModifierMask == .command)
            let lead = try menu(b, in: context)
            #expect(lead.item(withTitle: "打开")?.keyEquivalent == "o")
            let local = try #require(lead.item(withTitle: "快速查看"))
            #expect(local.keyEquivalent == " " && local.keyEquivalentModifierMask == .shift)
            #expect(try menu(b, in: context, focused: false).item(withTitle: "快速查看")?.keyEquivalent == "")
            #expect(browser.selectedIDs == [a.id] && browser.focusedID == b.id)
        }
    }

    @Test func directoryOpenHintsFollowFocusRemappingAndVisibility() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, root in
            try FileManager.default.createDirectory(at: root.appending(path: "Other"), withIntermediateDirectories: false)
            browser.retryLoad()
            await browser.loadPending()
            let context = context(browser)
            let layout = try #require(context.layout)
            let folder = try #require(browser.visibleItems.first { $0.name == "subfolder" })
            let other = try #require(browser.visibleItems.first { $0.name == "Other" })
            let tab = ShortcutBinding(.openDirectory(.tab), [.init("j")], scope: .directory)
            let pane = ShortcutBinding(.openDirectory(.pane), [.init("k", modifiers: [.command, .option])])
            let changed = ShortcutBinding(.openDirectory(.tab), [.init("u")])
            var profile = SettingsProfile()
            try profile.set(.shortcuts(.init(rows: [tab, pane])), for: .shortcuts)
            browser.select([folder.id])
            let selected = try menu(folder, in: context, profile: profile)
            #expect(selected.item(withTitle: "在新标签页中打开")?.keyEquivalent == "j")
            #expect(selected.item(withTitle: "在新面板中打开")?.keyEquivalent == "k")
            let outside = try menu(other, in: context, profile: profile)
            #expect(outside.item(withTitle: "在新标签页中打开")?.keyEquivalent == "")
            #expect(outside.item(withTitle: "在新面板中打开")?.keyEquivalent == "")
            browser.selectionMode = .professional
            browser.focusRow(other.id)
            #expect(try menu(folder, in: context, profile: profile).item(withTitle: "在新面板中打开")?.keyEquivalent == "")
            #expect(try menu(other, in: context, profile: profile).item(withTitle: "在新面板中打开")?.keyEquivalent == "k")
            try profile.set(.shortcuts(.init(rows: [changed, pane])), for: .shortcuts)
            #expect(try menu(other, in: context, profile: profile).item(withTitle: "在新标签页中打开")?.keyEquivalent == "u")
            try profile.set(.flag(false), for: .menuShortcuts)
            let hidden = try menu(other, in: context, profile: profile)
            #expect(hidden.item(withTitle: "在新标签页中打开")?.keyEquivalent == "")
            #expect(hidden.item(withTitle: "在新面板中打开")?.keyEquivalent == "")
            let resolver = ShortcutResolver(profile: profile)
            #expect(!resolver.handle(tab.keys[0], in: context))
            try #require(resolver.handle(changed.keys[0], in: context))
            await layout.activePane.browser.loadPending()
            #expect(layout.activePane.browser.currentLocation == other.destination)
            #expect(browser.selectedIDs == [folder.id])
            layout.activePane.closeTab(layout.activePane.selectedTab.id)
            try #require(resolver.handle(pane.keys[0], in: context))
            await layout.activePane.browser.loadPending()
            #expect(layout.activePane.browser.currentLocation == other.destination)
            #expect(layout.panes.count == 2 && layout.panes.first?.browser === browser)
        }
    }

    @Test func openArchiveMatchesOnlyTheSingleCheckedArchive() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.zip", "B.txt"]) { browser, _ in
            let context = context(browser)
            let archive = try #require(browser.visibleItems.first { $0.name == "A.zip" })
            let text = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.selectionMode = .professional
            browser.select([archive.id], focus: text.id)
            let binding = ShortcutBinding(.window(.openArchive), [.init("j")])
            var profile = SettingsProfile()
            try profile.set(.shortcuts(.init(rows: [binding])), for: .shortcuts)
            #expect(try menu(archive, in: context, profile: profile).item(withTitle: "打开")?.keyEquivalent == "j")
            #expect(try menu(text, in: context, profile: profile).item(withTitle: "打开")?.keyEquivalent == "")
            browser.select([text.id], focus: archive.id)
            #expect(try menu(text, in: context, profile: profile).item(withTitle: "打开")?.keyEquivalent == "")
            #expect(try menu(archive, in: context, profile: profile).item(withTitle: "打开")?.keyEquivalent == "")
        }
    }

    @Test func remappingUsesScopeAndOneCompleteBindingWithoutRegisteringPrefixes() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, _ in
            var context = context(browser)
            let file = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            browser.select([file.id])
            let chord = ShortcutBinding(.name(.rename), try #require(ShortcutNotation.parse("⌥⌘J R")), scope: .file)
            let other = ShortcutBinding(.name(.rename), [.init("d", modifiers: .control)], scope: .directory)
            let single = ShortcutBinding(.name(.rename), [.init("r", modifiers: [.control, .shift])], scope: .file)
            var profile = SettingsProfile()
            try profile.set(.shortcuts(.init(rows: [other, chord, single])), for: .shortcuts)
            let first = try menu(file, in: context, profile: profile)
            let rename = try #require(first.item(withTitle: "重命名…"))
            #expect(rename.keyEquivalent == "r" && rename.keyEquivalentModifierMask == [.control, .shift])
            #expect(first.item(withTitle: "快速查看")?.keyEquivalent == "")
            try profile.set(.shortcuts(.init(rows: [chord, other])), for: .shortcuts)
            let second = try menu(file, in: context, profile: profile)
            #expect(second.item(withTitle: "重命名…（⌥⌘J R）")?.keyEquivalent == "")
            #expect(MenuShortcuts(context: context, profile: profile)?.allowsLocalKey(chord.keys[0]) == false)
            browser.selectionMode = .professional
            #expect(try menu(file, in: context, profile: profile).item(withTitle: "重命名…")?.keyEquivalent == "")
            browser.selectionMode = .standard
            context.focus = .text
            #expect(MenuShortcuts(context: context, profile: profile) == nil)
            context.focus = .browser
            try profile.set(.flag(false), for: .menuShortcuts)
            #expect(try menu(file, in: context, profile: profile).item(withTitle: "重命名…")?.keyEquivalent == "")
            let resolver = ShortcutResolver(profile: profile)
            #expect(resolver.handle(chord.keys[0], in: context))
            #expect(browser.nameEdit == nil)
            #expect(resolver.handle(chord.keys[1], in: context))
            #expect(browser.nameEdit?.name == "A.txt")
        }
    }

    @Test func reservedSpaceHidesUnfinishableChordsButNotTheirFirstStroke() throws {
        let browser = BrowserState()
        let context = context(browser)
        browser.filterOptions.multipleTerms = true
        browser.updateFilter("a")
        let chord = ShortcutBinding(.reverseSort, try #require(ShortcutNotation.parse("↩ Space")))
        var profile = SettingsProfile()
        try profile.set(.shortcuts(.init(rows: [chord])), for: .shortcuts)
        let hints = try #require(MenuShortcuts(context: context, profile: profile))
        #expect(hints.hint(for: .reverseSort) == nil)
        #expect(!hints.allowsLocalKey(chord.keys[0]))
        #expect(hints.allowsLocalKey(chord.keys[1]))
        browser.updateFilter("")
        #expect(MenuShortcuts(context: context, profile: profile)?.hint(for: .reverseSort) == .sequence("↩ Space"))
    }

    @Test func customSubmenuActionsAndInactivePanesUseExactTargets() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, _ in
            let context = context(browser)
            let file = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            browser.select([file.id])
            var profile = SettingsProfile()
            let rows: [ShortcutBinding] = [
                .init(.window(.zip), [.init("z", modifiers: .control)]),
                .init(.window(.chooseApplication), [.init("o", modifiers: .option)]),
                .init(.window(.copyList(.json)), [.init("j", modifiers: .control)]),
                .init(.window(.copyFolder), [.init("p", modifiers: .control)]),
                .init(.window(.copyAs(.name)), [.init("n", modifiers: .control)])
            ]
            try profile.set(.shortcuts(.init(rows: rows)), for: .shortcuts)
            let selected = try menu(file, in: context, profile: profile)
            #expect(selected.item(withTitle: "压缩")?.keyEquivalent == "")
            #expect(selected.item(withTitle: "压缩选项")?.submenu?.item(withTitle: "快速压缩为 ZIP")?.keyEquivalent == "z")
            var disabled = profile
            try disabled.set(.flag(false), for: .menuShortcuts)
            let hidden = try menu(file, in: context, profile: disabled)
            #expect(hidden.item(withTitle: "压缩")?.keyEquivalent == "")
            #expect(hidden.item(withTitle: "压缩选项")?.submenu?.item(withTitle: "快速压缩为 ZIP")?.keyEquivalent == "")
            #expect(selected.item(withTitle: "打开方式")?.submenu?.item(withTitle: "其他应用…")?.keyEquivalent == "o")
            let copy = try #require(selected.item(withTitle: "复制为")?.submenu)
            #expect(copy.item(withTitle: "文件名")?.keyEquivalent == "n")
            #expect(copy.item(withTitle: "文件名列表")?.submenu?.item(withTitle: "JSON")?.keyEquivalent == "j")
            #expect(try menu(nil, in: context, profile: profile).item(withTitle: "复制完整路径")?.keyEquivalent == "p")
            let layout = try #require(context.layout)
            layout.toggleSplit()
            try #require(layout.activePane.browser !== browser)
            let active = CommandContext(layout: layout, presentation: CommandPresentation())
            let target = try #require(ContextMenuTarget(browser: browser, item: file, layout: layout, presentation: nil))
            let inactive = FileMenu(target: target, preview: nil, shortcuts: MenuShortcuts(context: active, profile: .init()))
            #expect(inactive.makeMenu(settings: .init()).items.allSatisfy { $0.keyEquivalent.isEmpty })
        }
    }
}
