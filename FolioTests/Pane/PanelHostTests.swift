import Foundation
import Testing
@testable import Folio

@MainActor
struct PanelHostTests {
    @Test func independentPreviewsSurviveSelectionChangesAndSceneRestore() throws {
        let workspace = WorkspaceState()
        let layout = workspace.selectedTab.layout
        let browser = layout.activePane.browser
        #expect(PanePreview(selectionIn: browser) == nil)
        browser.select(["notes"])
        let notes = try #require(PanePreview(selectionIn: browser))
        let first = layout.openTool(.preview(nil))
        first.setFollow(.independent, in: layout, jobs: [])
        browser.select(["photo-2"])
        let photo = try #require(PanePreview(selectionIn: browser))
        let second = layout.openTool(.preview(nil))
        second.setFollow(.independent, in: layout, jobs: [])
        browser.navigate(to: SampleDirectorySource.cover)
        #expect(notes == .sample(SampleDirectorySource.root, "notes"))
        #expect(photo == .sample(SampleDirectorySource.root, "photo-2"))
        #expect(first.id != second.id)
        let data = try JSONEncoder().encode(SavedWindow(workspace, spaceID: UUID()))
        let restored = try JSONDecoder().decode(SavedWindow.self, from: data).restore().selectedTab.layout
        guard case let .split(_, .leaf(.browser(source)),
                              .split(_, .leaf(.tool(a)), .leaf(.tool(b)))) = restored.root else {
            Issue.record("lost preview panes")
            return
        }
        #expect(source.browser.currentLocation == SampleDirectorySource.cover)
        #expect(a.id == first.id && a.content == .preview(notes))
        #expect(b.id == second.id && b.content == .preview(photo))
        #expect(restored.targetPane == nil)
        restored.closeTool(a)
        restored.closeTool(a)
        #expect(restored.root.leaves.map(\.id) == [source.id, b.id])
        restored.closeTool(b)
        #expect(!restored.isSplit)
    }

    @Test func toolsDoNotBecomeFileTargetsOrReplaceTheLastBrowser() throws {
        let layout = PaneLayout()
        let a = layout.activePane
        let b = try #require(layout.split(a, along: .horizontal))
        let inspector = layout.openTool(.inspector(nil))
        let jobs = layout.openTool(.jobs(nil))
        let other = layout.openTool(.jobs(nil))
        #expect(jobs.id != other.id)
        #expect(layout.activePane === b && layout.targetPane === a)
        layout.restore(layout.root, active: jobs.id, target: inspector.id)
        #expect(layout.activePane === a && layout.targetPane === b)
        layout.close(a)
        layout.close(b)
        #expect(layout.activePane === b && layout.targetPane == nil)
        #expect(layout.panes.count == 1)
        layout.closeTool(jobs)
        #expect(layout.root.leaves.map(\.id) == [b.id, inspector.id, other.id])
        layout.toggleSplit()
        #expect(layout.activePane === b && !layout.isSplit)
        layout.restore(.leaf(.tool(jobs)), active: jobs.id, target: nil)
        #expect(layout.root.firstLeaf.browserPane === b)
    }

    @Test func onlyKnownToolKindsCanBeRestored() throws {
        let decoder = JSONDecoder()
        for key in ["directoryTree", "plugin", "compare"] {
            let bytes = try JSONSerialization.data(withJSONObject: [key: [String: String]()])
            #expect(throws: DecodingError.self) { try decoder.decode(ToolPane.Content.self, from: bytes) }
        }
    }
}
