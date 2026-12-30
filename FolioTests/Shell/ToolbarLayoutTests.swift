import Foundation
import Testing
@testable import Folio

@MainActor
struct ToolbarLayoutTests {
    @Test func unsupportedLayoutsAreRejectedWithoutRewritingActions() throws {
        var layout = ToolbarLayout()
        #expect(throws: SettingsError.self) { try ToolbarLayout.decode(unversionedData(for: layout)) }
        var extra = ExtraToolbar()
        extra.placement = .top
        extra.entries = [.init(.menu, actions: [.commandCenter, .fullSearch])]
        layout.extra = extra
        #expect(throws: SettingsError.self) { try ToolbarLayout.decode(JSONEncoder().encode(layout)) }
    }

    @Test func automaticAndExplicitLayoutsKeepTheirEntries() throws {
        var layout = ToolbarLayout(entries: [.button(.back), .button(.forward), .button(.split), .button(.inspector)])
        #expect(try ToolbarLayout.decode(JSONEncoder().encode(layout)) == layout)
        layout.mode = .icons
        #expect(try ToolbarLayout.decode(JSONEncoder().encode(layout)) == layout)
    }

    @Test func paneNavigationPreservesCustomButtonsAndLeavesMenusIntact() throws {
        var parent = ToolbarEntry.button(.parent)
        parent.title = "上级"
        parent.symbol = "folder"
        parent.hideUnavailable = true
        let back = ToolbarEntry.button(.back)
        let menu = ToolbarEntry(.menu, actions: [.forward, .reverseSort])
        let space = ToolbarEntry(.space)
        let split = ToolbarEntry.button(.split)
        let saved = ToolbarLayout(mode: .both, entries: [parent, menu, space, back, split])
        let layout = try ToolbarLayout.decode(JSONEncoder().encode(saved))
        #expect(layout.navigationEntries == [parent, back])
        #expect(layout.titleBarEntries == [menu, space, split])
        #expect(layout.entries == saved.entries)
        #expect(ToolbarLayout().navigationEntries.flatMap(\.actions) == [.back, .forward, .parent])
    }

    @Test func customizedSortButtonKeepsItsTitle() throws {
        var layout = ToolbarLayout()
        var sort = ToolbarEntry.button(.reverseSort)
        layout.entries.insert(sort, at: 2)
        #expect(try ToolbarLayout.decode(JSONEncoder().encode(layout)) == layout)
        sort.title = "Sort"
        layout.entries[2] = sort
        #expect(try ToolbarLayout.decode(JSONEncoder().encode(layout)) == layout)
    }

    private func unversionedData(for layout: ToolbarLayout) throws -> Data {
        let encoded = try JSONEncoder().encode(layout)
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "version")
        return try JSONSerialization.data(withJSONObject: json)
    }

    @Test func restoredPaneOverridesItsSpaceWithoutLeakingIntoOtherWindows() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "toolbars.json")
        let session = WindowSession()
        let paneID = session.workspace.activePane.id
        let scope = ToolbarStore.Scope(space: session.space.id, pane: paneID)
        let store = ToolbarStore(url: file)
        var menu = ToolbarEntry(.menu, actions: [.reverseSort, .switchPane])
        menu.title = "常用"
        menu.symbol = "star"
        menu.hideUnavailable = true
        let layout = ToolbarLayout(mode: .both, entries: [.button(.forward), .init(.divider), menu,
                                                         .init(.space), .button(.back)])
        try store.save(layout, for: scope.parent)
        #expect(store.resolved(scope) == layout)
        let local = ToolbarLayout(mode: .labels, entries: [.button(.selectAll)])
        try store.save(local, for: scope)
        let reopened = ToolbarStore(url: file)
        let restored = session.snapshot.restore()
        let restoredID = restored.activePane.id
        #expect(reopened.resolved(.init(space: scope.space, pane: restoredID)) == local)
        #expect(reopened.resolved(.init(space: scope.space, pane: UUID())) == layout)
        #expect(reopened.resolved(.init(space: UUID(), pane: paneID)) == nil)
        try reopened.save(nil, for: scope)
        #expect(reopened.resolved(scope) == layout)
        try reopened.save(nil, for: scope.parent)
        #expect(ToolbarStore(url: file).resolved(scope) == nil)
    }

    @Test func invalidCommandsAndMalformedGroupsNeverBecomeButtons() throws {
        let menu = ToolbarEntry(.menu, actions: [.back, .delete])
        let original = ToolbarLayout(entries: [menu])
        let data = try JSONEncoder().encode(original)
        #expect(try ToolbarLayout.decode(data) == original)
        let script = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "delete", with: "echo hello")
        #expect(throws: SettingsError.self) { try ToolbarLayout.decode(Data(script.utf8)) }
        #expect(!ToolbarLayout(entries: [menu, menu]).isValid)
        #expect(!ToolbarEntry(.menu).isValid)
        #expect(!ToolbarEntry(.menu, actions: [.delete, .delete]).isValid)
        #expect(!ToolbarEntry(.button, actions: [.open, .delete]).isValid)
        #expect(!ToolbarEntry(.divider, actions: [.delete]).isValid)
        var renamed = ToolbarEntry.button(.reverseSort)
        renamed.title = "echo hello"
        #expect(renamed.actions.first?.command == .reverseSort)
        renamed.symbol = "file:///tool"
        #expect(!renamed.isValid)
    }

    @Test func damagedFileFallsBackToNativeAndFailedSaveDoesNotPublish() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = Data("invalid".utf8)
        try bytes.write(to: file)
        let scope = ToolbarStore.Scope(space: UUID())
        let damaged = ToolbarStore(url: file)
        #expect(damaged.readError && damaged.resolved(scope) == nil)
        #expect(throws: SettingsError.self) { try damaged.save(nil, for: scope) }
        #expect(try Data(contentsOf: file) == bytes)
        let store = ToolbarStore(url: nil)
        let layout = ToolbarLayout()
        try store.save(layout, for: scope)
        #expect(throws: SettingsError.self) { try store.save(.init(entries: [.init(.button)]), for: scope) }
        #expect(store.resolved(scope) == layout)
    }

    @Test func unavailableMenuActionsCanBeHiddenAndNeverRetargetStalePanes() {
        let layout = PaneLayout()
        let context = CommandContext(layout: layout, presentation: CommandPresentation())
        var menu = ToolbarEntry(.menu, actions: [.switchPane, .reverseSort])
        let initial = menu.control(in: context)
        #expect(initial.actions == [.switchPane, .reverseSort])
        #expect(initial.id.enabled == [.reverseSort])
        #expect(!ToolbarAction.switchPane.isAvailable(in: context))
        #expect(ToolbarAction.reverseSort.isAvailable(in: context))
        menu.hideUnavailable = true
        #expect(menu.control(in: context).actions == [.reverseSort])
        layout.toggleSplit()
        #expect(menu.control(in: context).actions.isEmpty)
        ToolbarAction.reverseSort.command?.perform(in: context)
        #expect(context.browser.isAscending && layout.activePane.browser.isAscending)
        let split = CommandContext(layout: layout, presentation: CommandPresentation())
        let refreshed = menu.control(in: split)
        #expect(refreshed.actions == menu.actions)
        #expect(refreshed.id.enabled == [.switchPane, .reverseSort])
        #expect(refreshed.id != initial.id)
        let text = CommandContext(layout: layout, presentation: CommandPresentation(), focus: .text)
        #expect(menu.control(in: text).actions.isEmpty)
        #expect(ToolbarAction.allCases.compactMap(\.command).count == ToolbarAction.allCases.count - 1)
    }

    @Test func followsCurrentSettingsProfileUnlessModeIsExplicit() throws {
        var profile = SettingsProfile()
        var layout = ToolbarLayout()
        #expect(layout.displayMode(profile: profile) == .icons)
        try profile.set(.flag(true), for: .toolbarLabels)
        #expect(layout.displayMode(profile: profile) == .both)
        layout.mode = .labels
        #expect(layout.displayMode(profile: profile) == .labels)
    }
}
