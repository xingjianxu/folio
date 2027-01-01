import Foundation
import Testing
@testable import Folio

@MainActor
struct WorkspaceStateTests {
    private let url = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func versionThreePromotesEveryLayoutOnceWithoutChangingTheActiveSpace() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        var home = SpaceConfiguration(name: "设计", icon: "book", shortcut: "⌃⌘2")
        home.defaultSelection = .professional
        let existing = SpaceConfiguration(name: "设计 2")
        let group = TabGroup(name: "作品")
        let id = UUID()
        let encoder = JSONEncoder()
        func object<T: Encodable>(_ value: T) throws -> Any {
            try JSONSerialization.jsonObject(with: encoder.encode(value))
        }
        func scene(_ workspace: WorkspaceState) throws -> Any {
            let window = try #require(try object(SavedWindow(workspace, spaceID: home.id)) as? [String: Any])
            return try #require((window["scenes"] as? [Any])?.last)
        }
        let other = WorkspaceState()
        other.layout.toggleSplit()
        other.activePane.addTab().browser.navigate(to: SampleDirectorySource.album)
        other.isInspectorPresented = true
        let selected = WorkspaceState()
        selected.browser.navigate(to: SampleDirectorySource.cover)
        let entries: [[String: Any]] = [
            ["pinned": true, "group": try object(group), "content": try scene(other)],
            ["pinned": false, "content": try scene(selected)]
        ]
        for index in [2, 1] {
            let old: [String: Any] = [
                "activeSpaceID": home.id.uuidString, "bottomPanelHeight": 176, "jobs": [],
                "scenes": [home.id.uuidString, ["entries": entries, "selected": index]] as [Any]
            ]
            let bytes = try JSONSerialization.data(withJSONObject: [
                "version": 3, "spaces": try object([home, existing]), "windows": [id.uuidString, old] as [Any]
            ])
            try bytes.write(to: url)
            if index == 2 {
                #expect(throws: WindowSessionStore.Failure.invalidSpace) { try WindowSessionStore(url: url) }
                #expect(try Data(contentsOf: url) == bytes)
            }
        }
        let store = try WindowSessionStore(url: url)
        let session = store.open(id, multiple: false) { _ in }
        #expect(session.space == home)
        #expect(try WindowSessionStore(url: url).spaces == store.spaces)
        #expect(session.workspace.browser.currentLocation == SampleDirectorySource.cover)
        #expect(session.bottomPanel.height == 176)
        let promoted = try #require(store.spaces.first)
        #expect(store.spaces == [promoted, home, existing])
        #expect(promoted.name == "设计 3" && promoted.shortcut == nil && promoted.icon == home.icon)
        #expect(promoted.isPinned && promoted.group == group)
        try store.activate(promoted.id, in: session)
        #expect(session.workspace.layout.isSplit && session.workspace.isInspectorPresented)
        #expect(session.workspace.activePane.tabs.count == 2)
        #expect(session.workspace.browser.currentLocation == SampleDirectorySource.album)
        #expect(session.workspace.activePane.selectionMode == .professional)
        store.terminate()
        let reopened = try WindowSessionStore(url: url)
        #expect(reopened.spaces == store.spaces)
        let restored = reopened.open(id, multiple: false) { _ in }
        #expect(restored.space == promoted && restored.workspace.activePane.tabs.count == 2)
        try reopened.activate(home.id, in: restored)
        #expect(restored.workspace.browser.currentLocation == SampleDirectorySource.cover)
    }

    @Test func organizingSpacesPreservesLayoutsAndProtectsPinnedSpaces() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WindowSessionStore(url: url)
        let session = store.open(UUID(), multiple: false) { _ in }
        let switcher = SpaceSwitcher(store: store, session: session)
        let home = session.space
        session.workspace.layout.toggleSplit()
        var chrome = WindowLayout()
        chrome.setInspector(true, for: session.workspace)
        let design = SpaceConfiguration(name: "Design")
        try store.addSpace(design, activatingIn: session)
        let layout = session.workspace.layout
        switcher.beginGrouping()
        switcher.groupName = " Work "
        switcher.createGroup(for: design)
        let group = try #require(session.space.group)
        #expect(group.name == "Work")
        switcher.move(-1)
        #expect(store.spaces.first?.id == design.id)
        switcher.move(1)
        switcher.togglePin()
        #expect(store.spaces.first?.id == design.id && session.workspace.layout === layout)
        #expect(throws: WindowSessionStore.Failure.invalidSpace) { try store.removeSpace(design.id) }
        #expect(throws: WindowSessionStore.Failure.invalidSpace) { try store.moveSpace(session.space, by: 1) }
        switcher.step(1)
        #expect(session.space == home && session.workspace.layout.isSplit)
        #expect(chrome.showsInspector(for: session.workspace))
        switcher.setGroup(group)
        #expect(session.space.group == group)
        switcher.setGroup(nil)
        switcher.step(-1)
        #expect(session.space.id == design.id && !session.workspace.layout.isSplit)
        switcher.togglePin()
        try store.removeSpace(design.id)
        #expect(session.space == home && session.workspace.layout.isSplit)
        #expect(switcher.groups.isEmpty)
    }

    @Test func workspaceGroupsMoveTogetherAcrossGroupsAndRespectPinBoundaries() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WindowSessionStore(url: url)
        let session = store.open(UUID(), multiple: false) { _ in }
        let switcher = SpaceSwitcher(store: store, session: session)
        let a = session.space, b = SpaceConfiguration(name: "B")
        let c = SpaceConfiguration(name: "C"), d = SpaceConfiguration(name: "D")
        for space in [b, c, d] { try store.addSpace(space) }
        switcher.groupName = "AC"
        switcher.createGroup(for: a)
        let ac = try #require(session.space.group)
        switcher.activate(c.id)
        switcher.setGroup(ac)
        #expect(store.spaces.map(\.id) == [a.id, c.id, b.id, d.id])
        switcher.activate(b.id)
        switcher.groupName = "BD"
        switcher.createGroup(for: b)
        let bd = try #require(session.space.group)
        switcher.activate(d.id)
        switcher.setGroup(bd)
        switcher.activate(a.id)
        switcher.move(1)
        #expect(store.spaces.map(\.id) == [c.id, a.id, b.id, d.id])
        switcher.move(1)
        #expect(store.spaces.map(\.id) == [b.id, d.id, c.id, a.id])
        switcher.activate(c.id)
        switcher.move(-1)
        #expect(store.spaces.map(\.id) == [c.id, a.id, b.id, d.id])
        switcher.togglePin()
        #expect(throws: WindowSessionStore.Failure.invalidSpace) { try store.moveSpace(session.space, by: 1) }
        switcher.activate(a.id)
        switcher.move(1)
        #expect(store.spaces.map(\.id) == [c.id, b.id, d.id, a.id])
        switcher.activate(c.id)
        switcher.togglePin()
        #expect(store.spaces.map(\.id) == [b.id, d.id, a.id, c.id])
        #expect(try WindowSessionStore(url: url).spaces == store.spaces)
    }

    @Test func migratingWindowsKeepsIndependentGroupsWithTheSameNameDistinct() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let home = SpaceConfiguration(name: "设计")
        let first = TabGroup(name: "作品"), second = TabGroup(name: "作品")
        let ids = [UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }
        let encoder = JSONEncoder()
        func object<T: Encodable>(_ value: T) throws -> Any {
            try JSONSerialization.jsonObject(with: encoder.encode(value))
        }
        func legacyWindow(_ group: TabGroup) throws -> [String: Any] {
            let saved = try #require(try object(SavedWindow(WorkspaceState(), spaceID: home.id)) as? [String: Any])
            let scene = try #require((saved["scenes"] as? [Any])?.last)
            let extra: [String: Any] = ["pinned": false, "content": scene, "group": try object(group)]
            let entries: [[String: Any]] = [["pinned": false, "content": scene], extra, extra]
            return [
                "activeSpaceID": home.id.uuidString, "jobs": [],
                "scenes": [home.id.uuidString, ["entries": entries, "selected": 0]] as [Any]
            ]
        }
        let windows: [Any] = [ids[1].uuidString, try legacyWindow(second), ids[0].uuidString, try legacyWindow(first)]
        try JSONSerialization.data(withJSONObject: [
            "version": 3, "spaces": try object([home]), "windows": windows
        ]).write(to: url)
        let store = try WindowSessionStore(url: url)
        let groups = store.spaces.compactMap(\.group)
        #expect(groups.map(\.id) == [first.id, first.id, second.id, second.id])
        #expect(groups.map(\.name) == ["作品", "作品", "作品 2", "作品 2"])
        let reopened = try WindowSessionStore(url: url)
        #expect(reopened.spaces == store.spaces)
        for id in ids {
            #expect(reopened.open(id, multiple: true) { _ in }.space == home)
        }
    }

    @Test func shortcutImportKeepsValidBindingsAndRetiresObsoleteActions() throws {
        func binding(_ action: String, _ key: String) -> [String: String] {
            ["action": "window." + action, "scope": "browser", "keys": key]
        }
        let fields = [binding("closeTask", "⌃⌘U"), binding("taskBar", "⌃⌘J"),
                      binding("nextTask", "⌃⌘B"), binding("newTab", "⌃⌘L")]
        let overrides = try #require(ShortcutOverrides(fields: ["removed": [], "added": fields]))
        #expect(overrides.added.map(\.command) == [.window(.nextSpace), .window(.newTab)])
        #expect(overrides.fields["added"] == [binding("nextSpace", "⌃⌘B"), binding("newTab", "⌃⌘L")])
        #expect(ShortcutOverrides(fields: ["removed": [], "added": [binding("unknown", "⌃⌘U")]]) == nil)
        #expect(ShortcutOverrides(fields: ["removed": [], "added": [binding("closeTask", "⌘H")]]) == nil)
        #expect(WindowAction.newTab.title == "新建标签页")
        #expect(WindowAction.closeTab.title == "关闭当前标签页")
        #expect(ShortcutCatalog.byID["window.newTask"] == nil)
    }
}

extension WorkspaceStateTests {
    @Test func movingLayoutsBetweenWindowsPreservesBothDestinationsAndRejectsStaleMoves() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WindowSessionStore(url: url)
        let firstID = UUID(), secondID = UUID()
        let first = store.open(firstID, multiple: true) { _ in }
        let second = store.open(secondID, multiple: true) { _ in }
        let home = second.space
        second.workspace.browser.navigate(to: SampleDirectorySource.album)
        var studio = SpaceConfiguration(name: "Studio")
        studio.defaultSelection = .professional
        try store.addSpace(studio, activatingIn: first)
        first.workspace.activePane.selectionMode = .standard
        first.workspace.layout.toggleSplit()
        first.workspace.browser.navigate(to: SampleDirectorySource.cover)
        first.workspace.isInspectorPresented = true
        let target = try #require(store.destinations(for: first).first)
        #expect(!target.exchanges)
        let id = first.workspace.id
        second.hasAttachedSheet = { true }
        #expect(throws: WindowSessionStore.Failure.busyWindow) {
            try store.moveLayout(id, from: first, to: target)
        }
        #expect(first.workspace.id == id && second.workspace.id == target.layoutID)
        second.hasAttachedSheet = { false }
        try store.moveLayout(id, from: first, to: target)
        #expect(second.workspace.layout.isSplit && second.workspace.isInspectorPresented)
        #expect(second.workspace.browser.currentLocation == SampleDirectorySource.cover)
        #expect(second.workspace.layout.left.selectionMode == .standard)
        #expect(second.workspace.activePane.selectionMode == .professional)
        #expect(!first.workspace.layout.isSplit && first.space == studio)
        #expect(throws: WindowSessionStore.Failure.closedWindow) {
            try store.moveLayout(id, from: first, to: target)
        }
        first.workspace.browser.navigate(to: SampleDirectorySource.pages)
        let swap = try #require(store.destinations(for: first).first)
        #expect(swap.exchanges)
        try store.moveLayout(first.workspace.id, from: first, to: swap)
        #expect(first.workspace.layout.isSplit && first.workspace.isInspectorPresented)
        #expect(second.workspace.browser.currentLocation == SampleDirectorySource.pages)
        store.terminate()
        let next = try WindowSessionStore(url: url)
        let restored = next.open(secondID, multiple: true) { _ in }
        #expect(restored.workspace.browser.currentLocation == SampleDirectorySource.pages)
        try next.activate(home.id, in: restored)
        #expect(restored.workspace.browser.currentLocation == SampleDirectorySource.album)
        #expect(next.open(firstID, multiple: true) { _ in }.workspace.layout.isSplit)
    }
}
