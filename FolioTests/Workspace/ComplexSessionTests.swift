import Foundation
import Testing
@testable import Folio

@MainActor
struct ComplexSessionTests {
    @Test func reopeningTwoGroupsRestoresSourcesMembershipAndFloatingReturnSlots() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try WindowSessionStore(url: url)
        let session = store.open(UUID(), multiple: false) { _ in }
        let original = session.space
        let layout = session.workspace.selectedTab.layout
        let a = layout.activePane
        let b = try #require(layout.split(a, along: .horizontal))
        let c = try #require(layout.split(b, along: .vertical))
        let d = try #require(layout.split(c, along: .horizontal))
        a.browser.navigate(to: SampleDirectorySource.album)
        b.browser.navigate(to: SampleDirectorySource.pages)
        b.selectionMode = .professional
        let printGroup = PaneLinkGroup(name: "Print", tint: .blue, source: a.id)
        let webGroup = PaneLinkGroup(name: "Web", tint: .orange, source: d.id)
        for pane in [a, b] { pane.link.join(printGroup, from: pane) }
        for pane in [c, d] { pane.link.join(webGroup, from: pane) }
        layout.activate(b)
        layout.activate(c)
        layout.lockTarget(a)
        a.link.paused = true
        let inspector = layout.openTool(.inspector(nil))
        let terminal = layout.openTool(.terminal)
        inspector.setFollow(.group(printGroup.id), in: layout, jobs: [])
        terminal.setFollow(.group(webGroup.id), in: layout, jobs: [])
        inspector.floatingFrame = CGRect(x: -510, y: 145, width: 405, height: 320)
        for panel in [inspector, terminal] { layout.setFloating(true, for: panel) }
        let other = SpaceConfiguration(name: "Other")
        try store.addSpace(other, activatingIn: session)
        #expect(session.workspace.selectedTab.layout.floatingTools.isEmpty)
        store.terminate()

        let next = try WindowSessionStore(url: url)
        let window = next.open(UUID(), multiple: false) { _ in }
        try next.activate(original.id, in: window)
        let restored = window.workspace.selectedTab.layout
        #expect(restored.panes.map(\.id) == [a.id, b.id, c.id, d.id])
        #expect(restored.activePane.id == c.id)
        #expect(restored.previousPane?.id == b.id)
        #expect(restored.targetPane?.id == a.id)
        #expect(restored.linkGroups.map(\.name) == ["Print", "Web"])
        #expect(restored.linkGroups.map(\.tint) == [.blue, .orange])
        try #require(restored.panes.count == 4)
        let panes = restored.panes
        #expect(panes[1].selectionMode == .professional)
        #expect(panes[0].link.group === panes[1].link.group)
        #expect(panes[0].link.group !== printGroup)
        #expect(panes[0].link.paused)
        #expect(panes[0].link.root == SampleDirectorySource.album)
        #expect(panes[1].link.root == SampleDirectorySource.pages)
        #expect(restored.dockedRoot.leaves.map(\.id) == panes.map(\.id))
        #expect(restored.floatingTools.map(\.id) == [terminal.id, inspector.id])
        let check = try #require(restored.floatingTools.first { $0.id == inspector.id })
        let shell = try #require(restored.floatingTools.first { $0.id == terminal.id })
        #expect(check.floatingFrame == inspector.floatingFrame)
        #expect(check.source(in: restored) === panes[1])
        #expect(shell.source(in: restored) === panes[2])
        #expect(shell.content == .terminal)
        #expect(restored.terminals.all.isEmpty)
        restored.activate(panes[0])
        restored.activate(panes[3])
        #expect(check.source(in: restored) === panes[0])
        #expect(shell.source(in: restored) === panes[3])
        #expect(printGroup.source == b.id && webGroup.source == c.id)
        panes[0].browser.rowZoom = 1
        await restored.propagate(try #require(panes[0].linkEvent))
        #expect(panes[1].browser.rowZoom == 1)
        #expect(panes[2].browser.rowZoom == 0 && panes[3].browser.rowZoom == 0)
        for panel in restored.floatingTools { restored.setFloating(false, for: panel) }
        #expect(restored.dockedRoot.leaves.map(\.id) == layout.root.leaves.map(\.id))
        next.terminate()
    }

    @Test func missingBrowserRecoversWithoutRebindingTheLock() throws {
        let lock = UUID(), space = UUID()
        for content in [
            #""tree":{"leaf":{"_0":{"id":"\#(lock)"}}}"#,
            #""tree":{"leaf":{"_0":{"id":"\#(lock)","tool":{"terminal":{}}}}}"#
        ] {
            let data = """
            {"activeSpaceID":"\(space)","jobs":[],"scenes":["\(space)",{"entries":[{"pinned":true,
            "content":{\(content),"lockedTargetID":"\(lock)"}}],"selected":0}]}
            """
            let window = try JSONDecoder().decode(SavedWindow.self, from: Data(data.utf8))
            let task = window.restore().selectedTab
            let layout = task.layout
            #expect(task.isPinned)
            #expect(!layout.activePane.selectedTab.isPinned)
            #expect(layout.root.leaves.count == 1)
            #expect(layout.activePane.browser.currentLocation == SampleDirectorySource.root)
            #expect(layout.lockedTargetID == lock)
            layout.split(layout.activePane, along: .horizontal)
            #expect(layout.targetPane == nil && layout.lockedTargetProblem != nil)
        }
    }

    @Test func missingSelectedLocationDoesNotLockAnotherTabOrAnotherPane() throws {
        let space = UUID(), target = UUID(), source = UUID(), group = UUID()
        let tabs = #"{"entries":[{"pinned":false,"content":null}],"selected":0}"#
        let data = """
        {"activeSpaceID":"\(space)","jobs":[],"scenes":["\(space)",{"entries":[{"pinned":false,"content":{
            "active":"\(source)","target":"\(target)","lockedTargetID":"\(target)",
            "tree":{"split":{"_0":{"axis":"horizontal","ratio":0.6},
              "first":{"leaf":{"_0":{"id":"\(target)","tabs":\(tabs)}}},
              "second":{"split":{"_0":{"axis":"vertical","ratio":0.5},
                  "first":{"leaf":{"_0":{"id":"\(source)","tabs":\(tabs)}}},
                  "second":{"leaf":{"_0":{"id":"\(UUID())","tool":{"inspector":{}},
                    "follow":{"group":{"_0":"\(group)"}}}}}}}
            }}
        }}],"selected":0}]}
        """
        let window = try JSONDecoder().decode(SavedWindow.self, from: Data(data.utf8))
        let layout = window.restore().selectedTab.layout
        #expect(layout.activePane.id == source)
        #expect(layout.lockedTargetID == target)
        #expect(layout.targetPane == nil && layout.lockedTargetProblem != nil)
        guard case let .tool(tool) = layout.root.leaves.last else {
            Issue.record("Missing inspector")
            return
        }
        #expect(tool.source(in: layout) == nil)
        #expect(!tool.isFloating)
        layout.unlockTarget()
        #expect(layout.targetPane === layout.left)
    }
}
