import Foundation
import Testing
@testable import Folio

@MainActor
struct LayoutPresetTests {
    private typealias Sample = SampleDirectorySource
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func builtInsKeepActiveDirectoryAndFoldOtherLocationsIntoTabs() throws {
        let layout = PaneLayout()
        let original = layout.activePane
        original.browser.navigate(to: Sample.album)
        original.browser.select(["album-project"])
        original.togglePin(original.selectedTab.id)
        for (index, choice) in LayoutPreset.BuiltIn.allCases.enumerated() {
            choice.preset.apply(to: layout)
            #expect(layout.panes.count == index + 1)
            #expect(layout.activePane === original)
            #expect(layout.activePane.browser.selectedIDs == ["album-project"])
            #expect(Set(layout.panes.map(\.id)).count == index + 1)
        }
        let last = try #require(layout.panes.last)
        layout.activate(last)
        last.browser.navigate(to: Sample.pages)
        layout.lockTarget(original)
        layout.toggleMaximized()
        LayoutPreset.BuiltIn.single.preset.apply(to: layout)
        #expect(!layout.isMaximized && !layout.isSplit)
        #expect(layout.activePane === last)
        #expect(last.browser.currentLocation == Sample.pages)
        #expect(last.tabs.count == 4)
        #expect(last.tabs.first === original.selectedTab)
        #expect(last.tabs.first?.isPinned == true)
        #expect(layout.lockedTargetID == original.id)
        #expect(layout.targetPane == nil)
    }

    @Test func treeAndToolKindsPersistWithoutPathsOrJobsAcrossSpaces() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = try WindowSessionStore(url: root.appending(path: "windows.json"))
        let session = windows.open(UUID(), multiple: false) { _ in }
        let original = session.space
        let layout = session.workspace.layout
        layout.activePane.browser.navigate(to: Sample.album)
        layout.activePane.browser.select(["album-project"])
        let tool = layout.openTool(.preview(nil))
        tool.setFollow(.independent, in: layout, jobs: [])
        layout.openTool(.jobs(nil))
        layout.resize(to: 0.6, available: 800)
        guard case .split(let divider, _, _) = layout.root else {
            Issue.record("missing split")
            return
        }
        layout.setSizeLock(.second, on: divider.id, available: 800)
        let url = root.appending(path: "layouts.json")
        let store = try LayoutPresetStore(url: url)
        let preset = try LayoutPreset(name: "  Review ", layout: layout, includesTabs: false, includesLocations: false)
        try store.add(preset)
        #expect(!store.accepts("review"))
        #expect(!store.accepts("四栏"))
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("album"))
        var second = SpaceConfiguration(name: "开发")
        second.defaultSelection = .professional
        try windows.addSpace(second, activatingIn: session)
        let workspace = session.workspace
        workspace.activePane.addTab()
        workspace.browser.navigate(to: Sample.pages)
        let active = workspace.activePane
        let saved = try #require(try LayoutPresetStore(url: url).presets.first)
        saved.apply(to: workspace.layout)
        #expect(workspace.activePane === active)
        #expect(workspace.activePane.selectionMode == .professional)
        #expect(workspace.browser.currentLocation == Sample.pages)
        #expect(workspace.activePane.tabs.count == 2 && session.space == second)
        guard case .split(let split, _, .split(let inner, .leaf(.tool(let preview)), .leaf(.tool(let jobs)))) =
            workspace.layout.root else {
            Issue.record("missing tools")
            return
        }
        #expect(split.id != divider.id && split.ratio == 0.6)
        #expect(split.sizeLock?.length == 320)
        #expect(inner.axis == .vertical)
        #expect(preview !== tool && preview.content == .preview(nil))
        #expect(jobs.content == .jobs(nil))
        saved.apply(to: workspace.layout)
        if case .split(let again, _, _) = workspace.layout.root { #expect(again.id != split.id) }
        try windows.activate(original.id, in: session)
        #expect(session.workspace.browser.currentLocation == Sample.album)
        try store.remove(saved.id)
        #expect(try LayoutPresetStore(url: url).presets.isEmpty)
        windows.terminate()
    }

    @Test func locationsCanBeSavedIndependentlyOfTabOrganization() throws {
        let source = PaneLayout()
        let pane = source.activePane
        pane.browser.navigate(to: Sample.album)
        pane.togglePin(pane.selectedTab.id)
        pane.createGroup(named: "Art", for: pane.selectedTab.id)
        pane.addTab().browser.navigate(to: Sample.projects)
        pane.browser.navigate(to: Sample.pages)
        let tabs = try LayoutPreset(name: "Tabs", layout: source, includesTabs: true, includesLocations: false)
        let paths = try LayoutPreset(name: "Paths", layout: source, includesTabs: false, includesLocations: true)
        let both = try LayoutPreset(name: "Both", layout: source, includesTabs: true, includesLocations: true)
        let data = String(decoding: try JSONEncoder().encode(tabs), as: UTF8.self)
        #expect(!data.contains("projects") && !data.contains("pages") && !data.contains("album"))
        let single = PaneLayout()
        single.activePane.browser.navigate(to: Sample.cover)
        let previous = single.activePane.selectedTab
        tabs.apply(to: single)
        #expect(single.activePane.tabs.count == 2)
        #expect(single.activePane.selectedTab === previous)
        #expect(single.activePane.browser.currentLocation == Sample.cover)
        let destination = PaneLayout()
        destination.activePane.browser.navigate(to: Sample.cover)
        let other = destination.activePane.selectedTab
        destination.activePane.addTab().browser.navigate(to: Sample.empty)
        paths.apply(to: destination)
        #expect(destination.activePane.tabs.first === other)
        #expect(destination.activePane.browser.currentLocation == Sample.pages)
        #expect(!destination.activePane.browser.canGoBack)
        #expect(destination.activePane.groups.isEmpty)
        tabs.apply(to: destination)
        #expect(destination.activePane.tabs.map(\.browser.currentLocation) == [Sample.cover, Sample.pages])
        #expect(destination.activePane.groups.map(\.name) == ["Art"])
        #expect(destination.activePane.tabs.first?.isPinned == true)
        both.apply(to: destination)
        #expect(destination.activePane.tabs.map(\.browser.currentLocation) == [Sample.album, Sample.pages])
        #expect(destination.activePane.browser.goBack())
        #expect(destination.activePane.browser.currentLocation == Sample.projects)
        #expect(pane.browser.currentLocation == Sample.pages)
    }

    @Test func inaccessibleAndInvalidPresetsNeverOverwriteExistingData() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "layouts.json")
        let store = try LayoutPresetStore(url: url)
        let layout = PaneLayout()
        let preset = try LayoutPreset(name: "Daily", layout: layout, includesTabs: true, includesLocations: true)
        try store.add(preset)
        let bytes = try Data(contentsOf: url)
        #expect(throws: LayoutPreset.Failure.invalidName) { try store.add(preset) }
        #expect(try Data(contentsOf: url) == bytes)
        let empty = PaneState(browser: BrowserState(client: nil))
        layout.restore(.leaf(.browser(empty)), active: empty.id, target: nil)
        #expect(throws: LayoutPreset.Failure.unavailableLocation) {
            try LayoutPreset(name: "Missing", layout: layout, includesTabs: false, includesLocations: true)
        }
        let corrupt = Data(String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: #""selected":0"#, with: #""selected":100"#).utf8)
        try corrupt.write(to: url)
        #expect(throws: LayoutPreset.Failure.invalidLayout) { try LayoutPresetStore(url: url) }
        #expect(try Data(contentsOf: url) == corrupt)
    }
}

extension LayoutPresetTests {
    @Test func legacyTerminalsArePrunedWithoutLosingNeighboringPanes() throws {
        let layout = PaneLayout()
        _ = layout.split(layout.activePane, along: .horizontal)
        layout.openTool(.shelf)
        layout.openTool(.inspector(nil))
        layout.openTool(.shelf)
        let preset = try LayoutPreset(name: "旧布局", layout: layout, includesTabs: false, includesLocations: false)
        let data = String(decoding: try JSONEncoder().encode(preset), as: UTF8.self)
            .replacingOccurrences(of: "\"shelf\"", with: "\"terminal\"")
        let decoded = try JSONDecoder().decode(LayoutPreset.self, from: Data(data.utf8))
        let window = WindowSession()
        let restored = window.workspace.layout
        decoded.apply(to: restored)
        #expect(restored.panes.count == 2 && restored.root.leaves.count == 3)
        guard case .tool(let inspector) = restored.root.leaves.last else {
            Issue.record("旧布局丢失检查器")
            return
        }
        #expect(inspector.content == .inspector(nil))
        #expect(window.bottomPanel.tool == nil && window.bottomPanel.sessions.isEmpty)
        #expect(!String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self).contains("terminal"))
    }
}
