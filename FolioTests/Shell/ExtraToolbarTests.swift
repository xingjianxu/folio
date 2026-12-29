import Foundation
import Testing
@testable import Folio

@MainActor
struct ExtraToolbarTests {
    @Test func nativeDefaultsAndLegacyLayoutsDoNotOptIn() throws {
        let layout = ToolbarLayout()
        #expect(layout.usesNativeMain)
        #expect(layout.extra == nil && layout.showsActivity == nil)
        let old = try ToolbarLayout.decode(Data(#"{"mode":"icons","entries":[]}"#.utf8))
        #expect(old.extra == nil && old.showsActivity == nil)
        #expect(!old.usesNativeMain)
        var enabled = ToolbarLayout(extra: .init(placement: .left), showsActivity: true)
        #expect(enabled.usesNativeMain)
        enabled.entries[0].title = "返回"
        #expect(!enabled.usesNativeMain)
    }

    @Test func multiSelectionAndViewConditionsUseCurrentPane() throws {
        let layout = PaneLayout()
        let context = CommandContext(layout: layout, presentation: CommandPresentation())
        let browser = context.browser
        let first = try #require(browser.visibleItems.first)
        var extra = ExtraToolbar(placement: .bottom, view: .list)
        #expect(extra.visibleControls(in: context).isEmpty)
        browser.select([first.id])
        #expect(extra.visibleControls(in: context).isEmpty)
        extra.selection = .any
        #expect(!extra.visibleControls(in: context).isEmpty)
        extra.selection = .multiple
        BrowserCommand.selectAll.perform(in: context)
        let actions = extra.visibleControls(in: context)
        #expect(actions.count == extra.entries.count)
        #expect(actions.first?.id.enabled == [.clearSelection])
        #expect(actions.last?.id.enabled == [])
        extra.view = .gallery
        #expect(extra.visibleControls(in: context).isEmpty)
        extra.view = nil
        extra.entries = [.init(.divider), .button(.move)]
        extra.entries[1].hideUnavailable = true
        #expect(extra.visibleControls(in: context).isEmpty)
        extra.entries = [.button(.clearSelection)]
        layout.toggleSplit()
        let current = CommandContext(layout: layout, presentation: CommandPresentation())
        #expect(extra.visibleControls(in: current).isEmpty)
        BrowserCommand.clearSelection.perform(in: context)
        #expect(browser.selectedCount > 1)
    }

    @Test func restoredExtrasAndStaleActionsStayInTheirSpace() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = try WindowSessionStore(url: root.appending(path: "windows.json"))
        let session = sessions.open(UUID(), multiple: false) { _ in }
        let spaces = SpaceSwitcher(store: sessions, session: session)
        let layout = session.workspace.selectedTab.layout
        layout.toggleSplit()
        let old = CommandContext(layout: layout, presentation: CommandPresentation(), spaces: spaces)
        let scope = ToolbarStore.Scope(space: session.space.id, pane: layout.activePane.id)
        let file = root.appending(path: "toolbars.json")
        let store = ToolbarStore(url: file)
        let extra = ExtraToolbar(placement: .floating, selection: .always, rows: 2)
        let saved = ToolbarLayout(extra: extra, showsActivity: true)
        try store.save(saved, for: scope.parent)
        let restored = ToolbarStore(url: file)
        #expect(restored.resolved(scope) == saved)
        let other = SpaceConfiguration(name: "Other")
        try sessions.addSpace(other, activatingIn: session)
        #expect(restored.resolved(.init(space: session.space.id, pane: scope.pane)) == nil)
        let current = session.workspace.selectedTab
        #expect(!old.acceptsCommands)
        ToolbarAction.reverseSort.command?.perform(in: old)
        ToolbarAction.switchPane.command?.perform(in: old)
        ToolbarAction.copy.command?.perform(in: old)
        #expect(old.presentation?.transfer == nil)
        #expect(old.browser.isAscending && current.browser.isAscending)
        #expect(layout.activePane.browser === old.browser)
        #expect(old.target !== current.browser)
        spaces.activate(scope.space)
        #expect(!old.acceptsCommands)
        let active = session.workspace.selectedTab.activePane
        #expect(restored.resolved(.init(space: session.space.id, pane: active.id)) == saved)
    }

    @Test func importedExtraRejectsInvalidRowsAndNonBuiltinActions() throws {
        var extra = ExtraToolbar(placement: .right, rows: 3, entries: [.init(.menu, actions: [.copy, .move])])
        let saved = ToolbarLayout(extra: extra)
        let data = try JSONEncoder().encode(saved)
        #expect(try ToolbarLayout.decode(data) == saved)
        let bad = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "move", with: "run script")
        #expect(throws: SettingsError.self) { try ToolbarLayout.decode(Data(bad.utf8)) }
        extra.rows = 0
        #expect(!ToolbarLayout(extra: extra).isValid)
        extra.rows = 4
        #expect(!ToolbarLayout(extra: extra).isValid)
        extra.rows = 1
        extra.entries = [.init(.space)]
        #expect(!ToolbarLayout(extra: extra).isValid)
    }
}
