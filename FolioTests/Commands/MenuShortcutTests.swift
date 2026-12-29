import AppKit
import SwiftUI
import Testing
@testable import Folio

@MainActor
struct MenuShortcutTests {
    private func context(_ browser: BrowserState) -> CommandContext {
        let session = WindowSession()
        let layout = session.workspace.selectedTab.layout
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

    @Test func selectedAndUnselectedRowsReflectTheKeyboardSelection() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt", "B.txt"]) { browser, _ in
            let context = context(browser)
            let a = try #require(browser.visibleItems.first { $0.name == "A.txt" })
            let b = try #require(browser.visibleItems.first { $0.name == "B.txt" })
            browser.select([a.id])
            let selected = try menu(a, in: context)
            let rename = try #require(selected.item(withTitle: "重命名…"))
            #expect(rename.keyEquivalent == "\r" && rename.keyEquivalentModifierMask.isEmpty)
            #expect(selected.item(withTitle: "快速查看")?.keyEquivalent == " ")
            #expect(selected.item(withTitle: "打开")?.keyEquivalent == "o")
            let deletion = try #require(selected.items.first { $0.keyEquivalent == "\u{8}" })
            #expect(deletion.keyEquivalentModifierMask == .command)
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
            #expect(selected.item(withTitle: "压缩")?.submenu?.item(withTitle: "快速压缩为 ZIP")?.keyEquivalent == "z")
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
