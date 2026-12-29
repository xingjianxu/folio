import Foundation
import Testing
@testable import Folio

@MainActor
struct ToolFollowTests {
    @Test func defaultTracksActivePaneAndBoundPreviewTracksItsOwnLocationTabs() throws {
        let layout = PaneLayout()
        let first = layout.activePane
        first.browser.select(["notes"])
        let automatic = layout.openTool(.preview(nil))
        let bound = layout.openTool(.preview(nil))
        #expect(automatic.follow == .automatic)
        bound.setFollow(.bound(first.id), in: layout, jobs: [])
        let second = try #require(layout.split(first, along: .vertical))
        #expect(automatic.displayed(in: layout, jobs: []) == .preview(nil))
        second.browser.select(["report"])
        let report = ToolPane.Content.preview(.sample(SampleDirectorySource.root, "report"))
        let notes = ToolPane.Content.preview(.sample(SampleDirectorySource.root, "notes"))
        #expect(automatic.displayed(in: layout, jobs: []) == report)
        #expect(bound.displayed(in: layout, jobs: []) == notes)
        layout.swapPositions()
        let tab = first.addTab()
        #expect(bound.displayed(in: layout, jobs: []) == .preview(nil))
        tab.browser.select(["photo-2"])
        #expect(bound.displayed(in: layout, jobs: []) == .preview(.sample(SampleDirectorySource.root, "photo-2")))
        first.closeTab(tab.id)
        #expect(bound.displayed(in: layout, jobs: []) == notes)
        #expect(layout.activePane === second && layout.targetPane === first)
        layout.activate(first)
        #expect(automatic.displayed(in: layout, jobs: []) == notes)
    }

    @Test func missingBindingSurvivesRelaunchAndNeverFindsTheSameNameInAnotherPane() throws {
        let workspace = WorkspaceState()
        let layout = workspace.selectedTab.layout
        let source = layout.activePane
        source.browser.select(["notes"])
        let other = try #require(layout.split(source, along: .horizontal))
        other.browser.navigate(to: SampleDirectorySource.projects)
        other.browser.select(["project-notes"])
        #expect(source.browser.selectedItems.first?.name == other.browser.selectedItems.first?.name)
        let preview = layout.openTool(.preview(nil))
        preview.setFollow(.bound(source.id), in: layout, jobs: [])
        #expect(preview.displayed(in: layout, jobs: []) == .preview(.sample(SampleDirectorySource.root, "notes")))
        layout.close(source)
        #expect(preview.displayed(in: layout, jobs: []) == nil)
        let restored = try roundTrip(workspace)
        let tool = try #require(tools(restored).first)
        #expect(tool.follow == .bound(source.id))
        #expect(tool.displayed(in: restored, jobs: []) == nil)
        tool.setFollow(.independent, in: restored, jobs: [])
        #expect(tool.follow == .bound(source.id))
        tool.setFollow(.automatic, in: restored, jobs: [])
        #expect(tool.displayed(in: restored, jobs: []) == .preview(.sample(SampleDirectorySource.projects, "project-notes")))
    }

    @Test func independentInspectorKeepsMultiSelectionWhileBoundInspectorContinuesUpdating() throws {
        let workspace = WorkspaceState()
        let layout = workspace.selectedTab.layout
        let first = layout.activePane
        first.browser.select(["notes", "report"])
        let details = try #require(InspectorDetails(browser: first.browser))
        let frozen = layout.openTool(.inspector(nil))
        let live = layout.openTool(.inspector(nil))
        frozen.setFollow(.independent, in: layout, jobs: [])
        live.setFollow(.bound(first.id), in: layout, jobs: [])
        let second = try #require(layout.split(first, along: .horizontal))
        first.browser.select(["photo-2"])
        second.browser.select(["report"])
        let restored = try roundTrip(workspace)
        let panes = tools(restored)
        try #require(panes.count == 2)
        #expect(panes[0].displayed(in: restored, jobs: []) == .inspector(details))
        #expect(panes[1].source(in: restored)?.id == first.id)
        let photo = try #require(InspectorDetails(browser: first.browser))
        #expect(panes[1].displayed(in: restored, jobs: []) == .inspector(photo))
        panes[0].setFollow(.automatic, in: restored, jobs: [])
        #expect(panes[0].displayed(in: restored, jobs: []) == .inspector(InspectorDetails(browser: second.browser)))
    }

    @Test func independentJobsKeepOnlyCapturedIdentitiesAndSelectionUsesResourceIDs() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["File.txt"]) { browser, _ in
            let file = try #require(browser.visibleItems.first { $0.name == "File.txt" })
            var first = FolioJobSnapshot()
            first.summary.jobID = "one"
            var item = FolioJobItemResult()
            item.source.id = try #require(file.resource?.id)
            first.items = [item]
            var second = first
            second.summary.jobID = "two"
            second.items[0].source.id.objectID = "unrelated"
            let reference = SavedJob(first.summary)
            #expect(ToolPane.references(in: [first, second], matching: [file]) == [reference])
            let layout = PaneLayout()
            let tool = layout.openTool(.jobs(nil))
            tool.setFollow(.independent, in: layout, jobs: [first])
            first.summary.revision += 1
            #expect(tool.displayed(in: layout, jobs: [first, second]) == .jobs([reference]))
            tool.setFollow(.automatic, in: layout, jobs: [])
            #expect(tool.displayed(in: layout, jobs: [first, second]) == .jobs([reference, SavedJob(second.summary)]))
        }
    }

    @Test func olderWindowKeepsItsOriginalPreviewWhileOtherToolsFollow() throws {
        let workspace = WorkspaceState()
        let layout = workspace.selectedTab.layout
        layout.activePane.browser.select(["notes"])
        layout.openTool(.preview(nil)).setFollow(.independent, in: layout, jobs: [])
        layout.openTool(.inspector(nil))
        layout.openTool(.jobs(nil))
        layout.activePane.browser.select(["report"])

        // Older payloads omit the follow field.
        func legacy(_ value: Any) -> Any {
            if let fields = value as? [String: Any] {
                return fields.filter { $0.key != "follow" }.mapValues(legacy)
            }
            if let list = value as? [Any] { return list.map(legacy) }
            return value
        }
        let data = try JSONEncoder().encode(SavedWindow(workspace, spaceID: UUID()))
        let object = try JSONSerialization.jsonObject(with: data)
        let old = try JSONSerialization.data(withJSONObject: legacy(object))
        let restored = try JSONDecoder().decode(SavedWindow.self, from: old).restore().selectedTab.layout
        let panes = tools(restored)
        #expect(panes.map(\.follow) == [.independent, .automatic, .automatic])
        #expect(panes.first?.displayed(in: restored, jobs: []) == .preview(.sample(SampleDirectorySource.root, "notes")))
    }

    private func tools(_ layout: PaneLayout) -> [ToolPane] {
        layout.root.leaves.compactMap { if case let .tool(tool) = $0 { tool } else { nil } }
    }

    private func roundTrip(_ workspace: WorkspaceState) throws -> PaneLayout {
        let data = try JSONEncoder().encode(SavedWindow(workspace, spaceID: UUID()))
        return try JSONDecoder().decode(SavedWindow.self, from: data).restore().selectedTab.layout
    }
}
