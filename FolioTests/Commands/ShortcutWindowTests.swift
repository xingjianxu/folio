import SwiftUI
import Testing
@testable import Folio

@MainActor
struct ShortcutWindowTests {
    @Test func reopeningUsesCurrentPaneAndBrowserFocusOnly() throws {
        let session = WindowSession()
        let layout = session.workspace.layout
        let pane = layout.activePane
        let command = BrowserCommand.window(.reopenClosedTab)
        let key = try #require(ShortcutNotation.parse("⇧⌘T")?.first)
        let resolver = ShortcutResolver(profile: SettingsProfile())
        let tab = pane.addTab()
        tab.browser.navigate(to: SampleDirectorySource.cover)
        pane.closeTab(tab.id)
        var ctx = context(session)
        #expect(CommandResult.search(">恢复关闭", in: ctx).map(\.id) == [command])
        for focus in [BrowserCommandFocus.text, .terminal, .shelf] {
            ctx.focus = focus
            #expect(!resolver.handle(key, in: ctx))
        }
        ctx.focus = .browser
        #expect(!resolver.handle(key, in: ctx, repeated: true))
        #expect(!resolver.handle(key, in: ctx, composing: true))
        layout.toggleSplit()
        #expect(!resolver.handle(key, in: ctx))
        #expect(!resolver.handle(key, in: context(session)))
        layout.activate(pane)
        #expect(resolver.handle(key, in: context(session)))
        #expect(pane.browser.currentLocation == SampleDirectorySource.cover)
        #expect(!command.isAvailable(in: context(session)))
        #expect(!resolver.handle(key, in: context(session)))
        #expect(pane.tabs.count == 2)
    }

    private func context(_ session: WindowSession, present: @escaping (WindowAction) -> Void = { _ in }) -> CommandContext {
        var context = CommandContext(layout: session.workspace.layout, presentation: CommandPresentation())
        context.window = ShortcutWindow(session: session, favorites: FavoritePresentation(), present: present)
        return context
    }

    @Test func closeTabClosesTheWindowOnlyWhenItIsTheSoleBrowserTab() throws {
        let session = WindowSession()
        let workspace = session.workspace
        let left = workspace.activePane
        left.addTab()
        workspace.layout.split(left, along: .horizontal)
        let right = try #require(workspace.layout.panes.first { $0 !== left })
        workspace.layout.activate(right)
        let first = right.selectedTab
        right.addTab()
        var actions = [WindowAction]()
        let resolver = ShortcutResolver(profile: SettingsProfile())
        func press(_ key: String) -> Bool {
            resolver.handle(ShortcutNotation.parse(key)![0], in: context(session) { actions.append($0) })
        }
        #expect(press("⌘W"))
        #expect(right.selectedTab === first)
        #expect(!press("⌘W"))
        right.togglePin(first.id)
        #expect(!press("⌘W"))
        #expect(actions.isEmpty)
        #expect(press("⌘Q"))
        #expect(actions == [.closeWindow])
        #expect(session.workspace === workspace)
        #expect(workspace.layout.panes.count == 2)
        #expect(left.tabs.count == 2)
        #expect(press("⇧⌘W"))
        #expect(workspace.layout.panes.count == 1)
        #expect(press("⌘W"))
        #expect(left.tabs.count == 1 && left.closedTabs.count == 1)
        #expect(press("⌘W"))
        #expect(actions == [.closeWindow, .closeWindow])
        #expect(left.tabs.count == 1 && left.closedTabs.count == 1)
    }

    @Test func pinnedConfirmationRequiresItsOriginalTabAndCloseScope() {
        let session = WindowSession()
        let pane = session.workspace.activePane
        let first = pane.selectedTab
        let second = pane.addTab()
        pane.togglePin(second.id)
        var request: ShortcutRequest?
        let original = context(session) { request = ShortcutRequest(action: $0, pane: pane) }
        BrowserCommand.window(.closeTab).perform(in: original)
        #expect(request?.action == .closeTab)
        #expect(second.isPinned && pane.tabs.count == 2)
        pane.selectTab(first.id)
        request?.confirm(in: context(session))
        #expect(pane.tabs.count == 2)
        pane.selectTab(second.id)
        let valid = ShortcutRequest(action: .closeTab, pane: pane)
        valid.confirm(in: context(session))
        #expect(pane.selectedTab === first)
        pane.togglePin(first.id)
        var actions: [WindowAction] = []
        let closing = context(session) { actions.append($0) }
        let last = ShortcutRequest(action: .closeTab, pane: pane)
        #expect(last.closesWindow)
        let extra = pane.addTab()
        pane.selectTab(first.id)
        last.confirm(in: closing)
        #expect(actions.isEmpty && pane.tabs.count == 2)
        let closeTabOnly = ShortcutRequest(action: .closeTab, pane: pane)
        pane.closeTab(extra.id)
        closeTabOnly.confirm(in: closing)
        #expect(actions.isEmpty && pane.tabs.count == 1)
        last.confirm(in: closing)
        #expect(actions == [.closeWindow])
        #expect(pane.selectedTab === first && first.isPinned)
    }

    @Test func targetIdentitySurvivesRenameAndRejectsReplacement() throws {
        let session = WindowSession()
        let pane = session.workspace.activePane
        let source = pane.selectedTab
        pane.createGroup(named: "项目", for: source.id)
        let group = try #require(source.group)
        let next = pane.addTab()
        let command = BrowserCommand.window(.group, group.id.uuidString)
        source.group?.name = "工作"
        command.perform(in: context(session))
        #expect(next.group?.name == "工作")
        pane.setGroup(nil, for: next.id)
        pane.setGroup(nil, for: source.id)
        pane.createGroup(named: "工作", for: source.id)
        #expect(!command.isAvailable(in: context(session)))
        command.perform(in: context(session))
        #expect(next.group == nil)
        var action: WindowAction?
        BrowserCommand.window(.group).perform(in: context(session) { action = $0 })
        #expect(action == .group)
    }

    @Test func targetPickerRejectsChangedSelectionAndRepeatsDoNotCloseTabs() throws {
        let session = WindowSession()
        let pane = session.workspace.activePane
        let browser = pane.browser
        let item = try #require(browser.visibleItems.first)
        let request = ShortcutRequest(action: .copyPreset, pane: pane)
        browser.select([item.id])
        #expect(request.current(in: context(session)) == nil)
        pane.addTab()
        let resolver = ShortcutResolver(profile: SettingsProfile())
        #expect(!resolver.handle(.init("w"), in: context(session), repeated: true))
        #expect(pane.tabs.count == 2)
    }

    @Test func legacySpaceNumbersAreDisjointFromViews() throws {
        let session = WindowSession()
        let ctx = context(session)
        let resolver = ShortcutResolver(profile: SettingsProfile())
        for (i, kind) in [FileViewKind.grid, .list, .columns, .gallery].enumerated() {
            let key = "⌘\(i + 1)"
            #expect(resolver.handle(ShortcutNotation.parse(key)![0], in: ctx))
            #expect(ctx.browser.viewKind == kind)
            let space = SpaceConfiguration(shortcut: key)
            #expect(space.effectiveShortcut == "⌃" + key)
            #expect(ShortcutBinding.reserved(ShortcutNotation.parse("⌃" + key)!) != nil)
        }
    }
}
