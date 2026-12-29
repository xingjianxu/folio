import Foundation
import Testing
@testable import Folio

@MainActor
struct BrowserGraphTests {
    private typealias Key = BrowserGraph.Key
    private typealias Edge = BrowserGraph.Edge
    private let a = Key(kind: .file, id: String(repeating: "a", count: 32))
    private let b = Key(kind: .file, id: String(repeating: "b", count: 32))
    private let album = Key(kind: .collection, id: String(repeating: "b", count: 32))
    private let source = FolioSourceKey.with {
        $0.instanceID = "fixture"
        $0.sourceID = "disk"
    }

    private func target(_ key: Key) -> FolioInspectorRelationTarget {
        var target = FolioInspectorRelationTarget()
        target.key = key.identifier
        target.name = "Same name"
        if key.kind == .file {
            target.resource.id.source = source
            target.resource.id.objectID = key.id
            target.resource.displayName = target.name
            target.resource.address.local.path = Data(("/" + key.id).utf8)
            target.resource.capabilities.read = true
        }
        return target
    }

    private func link(_ file: FolioInspectorRelationTarget, _ scope: Folio.AttributeScope = .global) -> FolioInspectorRelationBacklink {
        .with {
            $0.source = file
            $0.fieldLabel = "引用"
            $0.scope = scope
        }
    }

    @Test func reciprocalLinksSelfLoopAndSameNamedCollectionHaveUniqueTypedNodes() throws {
        var snapshot = FolioInspectorRelationSnapshot()
        snapshot.targets = [target(a), target(b), target(album)]
        snapshot.backlinks = [link(target(a)), link(target(b)), link(target(b))]
        let loop = Edge(from: a, to: a, scope: .global, label: "引用")
        let forward = Edge(from: a, to: b, scope: .global, label: "引用")
        let reverse = Edge(from: b, to: a, scope: .global, label: "引用")
        let related = Edge(from: a, to: album, scope: .global, label: "归档")
        let graph = try BrowserGraph(center: a, outgoing: [loop, forward, related, forward, reverse],
                                     snapshot: snapshot, source: source, project: nil)
        #expect(graph.center.id == a)
        #expect(graph.neighbors.map(\.id) == [b, album])
        #expect(graph.edges == [a: [loop], b: [forward, reverse], album: [related]])
    }

    @Test func onlyActiveProjectAndGlobalRelationshipsCanContributeLabelsAndCounts() throws {
        var snapshot = FolioInspectorRelationSnapshot()
        let project = Folio.AttributeScope.collectionMember(collectionID: album.id)
        let foreign = Folio.AttributeScope.collectionMember(collectionID: "another")
        snapshot.targets = [target(album)]
        snapshot.backlinks = [link(target(a)), link(target(a), project), link(target(b), foreign)]
        snapshot.hasMoreBacklinks = true
        let graph = try BrowserGraph(center: album, outgoing: [], snapshot: snapshot, source: source, project: project)
        #expect(graph.truncated)
        #expect(graph.neighbors.map(\.id) == [a])
        #expect(graph.edges[a]?.map(\.scope) == [.global, project])
        let global = try BrowserGraph(center: album, outgoing: [], snapshot: snapshot, source: source, project: nil)
        #expect(global.edges[a]?.map(\.scope) == [.global])
        #expect(global.edges[b] == nil)
    }

    @Test func unreadableMovedForeignAndMalformedTargetsDropBothDirectionsAndCannotBeCenters() throws {
        var denied = target(b)
        denied.resource.capabilities.read = false
        var moved = target(b)
        moved.clearResource()
        var foreign = target(b)
        foreign.resource.id.source.instanceID = "other"
        var malformed = target(b)
        malformed.key = "file:/secret"
        var missing = target(album)
        missing.name = ""
        let hidden = [denied, moved, foreign, malformed, missing]
        for item in hidden {
            var snapshot = FolioInspectorRelationSnapshot()
            snapshot.targets = [target(a), item]
            snapshot.backlinks = [link(item)]
            let key = item.key == album.identifier ? album : b
            let edge = Edge(from: a, to: key, scope: .global, label: "Private")
            let graph = try BrowserGraph(center: a, outgoing: [edge], snapshot: snapshot, source: source, project: nil)
            #expect(graph.neighbors.isEmpty)
            #expect(graph.edges.isEmpty)
            #expect(throws: InspectorFailure.unavailable) {
                try BrowserGraph(center: key, outgoing: [], snapshot: snapshot, source: source, project: nil)
            }
        }
    }

    @Test(arguments: BrowserSelectionMode.allCases)
    func namedGraphRetainsVisibleSelectionWithoutSavingNodes(mode: BrowserSelectionMode) throws {
        let browser = BrowserState(items: SampleDirectorySource.rootItems)
        browser.selectionMode = mode
        browser.select(["notes"], focus: "notes")
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        try views.saveAs("列表")
        let list = try #require(views.active)
        browser.viewKind = .graph
        try views.saveAs("关系")
        let graph = try #require(views.active)
        try views.select(list.id)
        #expect(browser.presentedKind == .list)
        try views.select(graph.id)
        #expect(browser.presentedKind == .graph)
        #expect(browser.selectedIDs == ["notes"])
        #expect(graph.canvas == nil)
    }
}
