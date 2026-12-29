import Foundation
import Testing
@testable import Folio

@MainActor
struct PaneLinkTests {
    private func withGroups(_ check: @MainActor (PaneLayout, PaneState, PaneState, PaneState, PaneState) async throws -> Void) async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let root = try #require(browser.currentLocation)
            let localFiles = try #require(browser.localFiles)
            @MainActor func member(_ name: String) async throws -> PaneState {
                let base = folder.appending(path: name)
                let common = base.appending(path: "共同")
                try FileManager.default.createDirectory(at: common, withIntermediateDirectories: true)
                if name == "A" {
                    try FileManager.default.createDirectory(at: base.appending(path: "Only"), withIntermediateDirectories: true)
                }
                for file in ["One.txt", "Two.txt"] {
                    try Data().write(to: common.appending(path: file))
                }
                let location = try #require(root.replacingPath(Data(base.path.utf8)))
                let browser = BrowserState(client: localFiles)
                browser.navigate(to: location)
                await browser.loadPending()
                try #require(browser.currentLocation == location)
                return PaneState(browser: browser)
            }
            let a = try await member("A"), b = try await member("B")
            let c = try await member("C"), d = try await member("D")
            let layout = PaneLayout()
            func pair(_ x: PaneState, _ y: PaneState) -> PaneTree<PaneLeaf> {
                .split(PaneDivider(axis: .horizontal), first: .leaf(.browser(x)), second: .leaf(.browser(y)))
            }
            layout.restore(.split(PaneDivider(axis: .vertical), first: pair(a, b), second: pair(c, d)),
                           active: a.id, target: b.id)
            layout.createLinkGroup(" 蓝组 ", tint: .blue, for: a)
            layout.setLinkGroup(a.link.group, for: b)
            layout.createLinkGroup("橙组", tint: .orange, for: c)
            layout.setLinkGroup(c.link.group, for: d)
            try await check(layout, a, b, c, d)
        }
    }

    private func visit(_ folder: String, in pane: PaneState) async throws -> PaneLinkEvent {
        let location = try #require(pane.browser.visibleItems.first { $0.name == folder }?.destination)
        pane.browser.navigate(to: location)
        await pane.browser.loadPending()
        try #require(pane.browser.currentLocation == location)
        return try #require(pane.linkEvent)
    }

    @Test func separateRootsMirrorOnceWithoutEchoAndToolsStayInTheirGroup() async throws {
        try await withGroups { layout, a, b, c, d in
            #expect(layout.linkGroups.map(\.name) == ["蓝组", "橙组"])
            #expect(layout.availableLinkName(" 蓝组") == nil)
            #expect(layout.availableLinkName(" ") == nil)
            let inspector = layout.openTool(.inspector(nil))
            inspector.setFollow(.group(try #require(a.link.group?.id)), in: layout, jobs: [])
            let target = try #require(b.browser.visibleItems.first { $0.name == "共同" }?.destination)
            let visitA = try await visit("共同", in: a)
            await layout.propagate(visitA)
            #expect(b.browser.currentLocation == target)
            #expect(a.browser.currentLocation != target)
            #expect(c.browser.tabTitle == "C" && d.browser.tabTitle == "D")
            let subscription = try #require(b.browser.subscriptionID)
            let item = try #require(a.browser.visibleItems.first)
            a.browser.select(Set(a.browser.visibleItems.map(\.id)), focus: item.id)
            a.browser.rowZoom = 1
            let change = try #require(a.linkEvent)
            await layout.propagate(change)
            #expect(b.browser.selectedIDs.count == 2)
            #expect(a.browser.selectedIDs.isDisjoint(with: b.browser.selectedIDs))
            #expect(b.browser.focusedID == b.browser.visibleItems.first?.id)
            #expect(b.browser.rowZoom == 1 && c.browser.rowZoom == 0)
            let receiver = try #require(b.linkEvent)
            a.browser.select([])
            await layout.propagate(receiver)
            #expect(a.browser.selectedIDs.isEmpty)
            await layout.propagate(try #require(a.linkEvent))
            #expect(b.browser.selectedIDs.isEmpty)
            #expect(b.browser.subscriptionID == subscription)

            layout.activate(c)
            let visitC = try await visit("共同", in: c)
            await layout.propagate(visitC)
            #expect(d.browser.tabTitle == "共同")
            d.browser.rowZoom = 3
            d.browser.select([try #require(d.browser.visibleItems.last?.id)])
            let update = try #require(d.linkEvent)
            await layout.propagate(update)
            #expect(c.browser.rowZoom == 3 && a.browser.rowZoom == 1)
            #expect(c.browser.selectedItems.first?.name == "Two.txt")
            c.browser.select([])
            await layout.propagate(update)
            #expect(c.browser.selectedIDs.isEmpty)
            #expect(inspector.source(in: layout) === a)
            layout.activate(b)
            #expect(inspector.source(in: layout) === b)
            layout.close(b)
            #expect(inspector.source(in: layout) === a)
            layout.setLinkGroup(nil, for: a)
            #expect(inspector.source(in: layout) == nil)
        }
    }

    @Test func missingPathPreservesReceiverAndReverseDirectionStillWorks() async throws {
        try await withGroups { layout, a, b, c, _ in
            let base = b.browser.currentLocation
            let subscription = b.browser.subscriptionID
            let missing = try await visit("Only", in: a)
            await layout.propagate(missing)
            #expect(b.link.paused)
            #expect(b.browser.currentLocation == base && b.browser.subscriptionID == subscription)
            #expect(!b.browser.canGoBack && b.browser.failedLocation == nil)
            #expect(c.browser.tabTitle == "C")
            let reverse = try await visit("共同", in: b)
            await layout.propagate(reverse)
            #expect(a.browser.tabTitle == "共同" && a.browser.currentLocation != b.browser.currentLocation)
            await layout.propagate(missing)
            #expect(a.browser.tabTitle == "共同" && b.browser.tabTitle == "共同")
            layout.setLinkGroup(nil, for: a)
            #expect(a.browser.goBack())
            await a.browser.loadPending()
            #expect(a.browser.tabTitle == "Only" && b.browser.tabTitle == "共同")
        }
    }

    @Test func flatSelectionMirrorsOnlyMatchingRelativePath() async throws {
        try await withGroups { layout, a, b, _, _ in
            func root(_ browser: BrowserState) throws -> URL {
                let path = try #require(browser.currentLocation?.fileLocation?.address.local.path)
                return URL(fileURLWithPath: String(decoding: path, as: UTF8.self))
            }
            let left = try root(a.browser), right = try root(b.browser)
            let other = right.appending(path: "末尾")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            try Data().write(to: other.appending(path: "One.txt"))
            try Data().write(to: other.appending(path: "Missing.txt"))
            try Data().write(to: left.appending(path: "共同/Missing.txt"))
            try Data().write(to: left.appending(path: "different"))
            try FileManager.default.createDirectory(at: right.appending(path: "different"), withIntermediateDirectories: false)
            for pane in [a, b] {
                pane.browser.showFlat(FlatOptions(mode: .mixed))
                await pane.browser.loadPending()
                try #require(pane.browser.errorMessage == nil)
            }
            let hits = a.browser.visibleItems.filter { ["One.txt", "Missing.txt", "different"].contains($0.name) }
            try #require(hits.count == 3)
            let lead = try #require(hits.first { $0.name == "One.txt" })
            a.browser.select(Set(hits.map(\.id)), focus: lead.id)
            await layout.propagate(try #require(a.linkEvent))
            let matching = try #require(b.browser.visibleItems.first {
                $0.name == "One.txt" && $0.flatOrigin?.label == right.appending(path: "共同").path
            })
            #expect(b.browser.selectedIDs == [matching.id])
            #expect(b.browser.focusedID == matching.id)
        }
    }

    @Test func outlineSelectionDoesNotFallBackToSameName() async throws {
        try await withGroups { layout, a, b, _, _ in
            let root = try #require(b.browser.currentLocation?.fileLocation?.address.local.path)
            try Data().write(to: URL(fileURLWithPath: String(decoding: root, as: UTF8.self)).appending(path: "One.txt"))
            b.browser.retryLoad()
            await b.browser.loadPending()
            try #require(b.browser.visibleItems.contains { $0.name == "One.txt" })
            let folder = try #require(a.browser.visibleItems.first { $0.name == "共同" })
            a.browser.setExpanded(true, item: folder)
            await a.browser.outline.branches[folder.id]?.reader?.value
            await a.browser.outline.update?.value
            let nested = try #require(a.browser.visibleItems.first { $0.name == "One.txt" })
            a.browser.select([nested.id])
            await layout.propagate(try #require(a.linkEvent))
            #expect(b.browser.selectedIDs.isEmpty)
            #expect(b.browser.focusedID == nil)
        }
    }

    @Test func relativePathsPreserveBytesAndRejectAmbiguousCandidates() {
        var location = FolioLocation()
        location.source.instanceID = "fixture"
        location.source.sourceID = "local"
        location.address.local.kind = .directory
        location.address.local.path = Data("/root".utf8)
        func file(_ path: Data, id: String) -> BrowserItem {
            var resource = FolioResource()
            resource.id.source = location.source
            resource.id.objectID = id
            resource.address.local.path = path
            resource.address.local.kind = .file
            return BrowserItem(id: id, name: "foo", kind: .file, resource: resource)
        }
        let path = Data("/root/".utf8) + [0xFF]
        let first = file(path, id: "1")
        let other = file(Data("/root/".utf8) + [0xFE], id: "2")
        let sibling = file(Data("/rooted/foo".utf8), id: "3")
        let unique = PaneLayout.relativeItems([first, first, other, sibling], in: BrowserLocation(location))
        #expect(unique.mapValues(\.id) == [Data([0xFF]): "1", Data([0xFE]): "2"])
        let replaced = file(path, id: "4")
        #expect(PaneLayout.relativeItems([first, replaced, first], in: BrowserLocation(location)).isEmpty)
    }

    @Test func obsoleteDirectoryReplyAndMissingToolGroupNeverFallBackToActivePane() async throws {
        try await withGroups { layout, a, b, _, _ in
            let base = b.browser.currentLocation
            let destination = try #require(b.browser.visibleItems.first { $0.name == "共同" }?.destination)
            do {
                try await b.browser.visitLinkedDirectory(destination) { false }
                Issue.record("A stale visit was applied")
            } catch is CancellationError {}
            #expect(b.browser.currentLocation == base && !b.browser.canGoBack)

            let group = try #require(a.link.group)
            let tool = ToolPane(content: .inspector(nil), follow: .group(group.id))
            #expect(tool.source(in: layout) === a)
            layout.setLinkGroup(nil, for: a)
            layout.setLinkGroup(nil, for: b)
            layout.createLinkGroup(group.name, tint: group.tint, for: a)
            #expect(tool.source(in: layout) == nil)
            #expect(tool.displayed(in: layout, jobs: []) == nil)
        }
    }

    @Test func refusesTraversalSiblingPrefixAndForeignSource() async throws {
        try await withGroups { _, a, b, _, _ in
            let base = try #require(a.link.root?.fileLocation)
            for suffix in ["nnex", "/../B", "/./共同"] {
                var location = base
                location.address.local.path.append(Data(suffix.utf8))
                #expect(b.link.destination(for: BrowserLocation(location), from: a.link) == nil)
            }
            var other = base
            other.source.instanceID = "different"
            #expect(b.link.destination(for: BrowserLocation(other), from: a.link) == nil)
        }
    }
}
