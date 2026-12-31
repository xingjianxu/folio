import Foundation
import Testing
@testable import Folio

@MainActor
struct SpaceSessionTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var url: URL { root.appending(path: "windows.json") }

    @Test func roundTripRestoresEachSpaceAndItsActivePaneAfterRelaunch() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WindowSessionStore(url: url)
        let session = store.open(UUID(), multiple: false) { _ in Issue.record("unexpected reopen") }
        let original = session.space
        #expect(store.spaces == [original])
        let first = session.workspace
        first.browser.navigate(to: SampleDirectorySource.cover)
        first.layout.toggleSplit()
        first.layout.resize(to: 0.35, available: 1000)
        first.activePane.addTab().browser.navigate(to: SampleDirectorySource.pages)
        first.isInspectorPresented = true
        first.layout.left.addTab().browser.navigate(to: SampleDirectorySource.empty)
        first.layout.left.selectTab(first.layout.left.tabs[0].id)

        var design = SpaceConfiguration(name: "设计")
        try store.addSpace(design)
        try store.activate(design.id, in: session)
        #expect(session.workspace.layout.left.tabs.count == 1)
        #expect(session.workspace.layout.right == nil)
        design.name = "画册"
        design.color = "orange"
        design.icon = "book"
        design.shortcut = "⌘3"
        design.favoriteScope = .space
        try store.updateSpace(design)
        #expect(session.space == design)
        let second = session.workspace
        second.layout.toggleSplit()
        second.browser.navigate(to: SampleDirectorySource.projects)
        second.layout.activate(second.layout.left)
        second.browser.navigate(to: SampleDirectorySource.album)
        second.browser.reverseSortOrder()
        second.layout.resize(to: 0.7, available: 1000)

        func checkOriginal(_ session: WindowSession) {
            #expect(session.space == original)
            #expect(session.workspace.layout.left.tabs.count == 2)
            #expect(session.workspace.layout.left.tabs.last?.browser.currentLocation == SampleDirectorySource.empty)
            let workspace = session.workspace
            #expect(workspace.isInspectorPresented)
            #expect(workspace.layout.splitRatio == 0.35)
            #expect(workspace.layout.left.browser.currentLocation == SampleDirectorySource.cover)
            #expect(workspace.activePane === workspace.layout.right)
            #expect(workspace.activePane.tabs.count == 2)
            #expect(workspace.browser.currentLocation == SampleDirectorySource.pages)
        }
        func checkDesign(_ session: WindowSession) {
            #expect(session.space == design)
            #expect(session.workspace.layout.left.tabs.count == 1)
            let workspace = session.workspace
            #expect(!workspace.isInspectorPresented)
            #expect(workspace.activePane === workspace.layout.left)
            #expect(workspace.layout.splitRatio == 0.7)
            #expect(workspace.layout.right?.browser.currentLocation == SampleDirectorySource.projects)
            #expect(workspace.browser.currentLocation == SampleDirectorySource.album)
            #expect(!workspace.browser.isAscending)
        }

        try store.activate(original.id, in: session)
        checkOriginal(session)
        try store.activate(design.id, in: session)
        checkDesign(session)
        store.terminate()
        let next = try WindowSessionStore(url: url)
        #expect(next.spaces == [original, design])
        let reopened = next.open(UUID(), multiple: false) { _ in Issue.record("unexpected reopen") }
        checkDesign(reopened)
        try next.activate(original.id, in: reopened)
        checkOriginal(reopened)
    }

    @Test func removingSharedSpaceUpdatesOpenAndUnopenedWindowsWithoutLosingOtherScenes() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WindowSessionStore(url: url)
        let firstID = UUID(), secondID = UUID()
        let first = store.open(firstID, multiple: true) { _ in }
        let second = store.open(secondID, multiple: true) { _ in }
        let original = first.space
        let draft = SpaceConfiguration(name: "临时")
        let archive = SpaceConfiguration(name: "归档")
        try store.addSpace(draft)
        try store.addSpace(archive)
        first.workspace.activePane.addTab().browser.navigate(to: SampleDirectorySource.cover)
        second.workspace.browser.reverseSortOrder()
        try store.activate(archive.id, in: first)
        first.workspace.browser.navigate(to: SampleDirectorySource.album)
        try store.activate(draft.id, in: first)
        try store.activate(draft.id, in: second)
        store.terminate()

        let next = try WindowSessionStore(url: url)
        let open = next.open(firstID, multiple: true) { #expect($0 == secondID) }
        try next.removeSpace(draft.id)
        #expect(next.spaces == [original, archive])
        #expect(open.space == original)
        #expect(open.workspace.activePane.tabs.count == 2)
        #expect(open.workspace.browser.currentLocation == SampleDirectorySource.cover)
        try next.activate(archive.id, in: open)
        #expect(open.workspace.browser.currentLocation == SampleDirectorySource.album)
        let pending = next.open(secondID, multiple: true) { _ in }
        #expect(pending.space == original)
        #expect(!pending.workspace.browser.isAscending)
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains(draft.id.uuidString))
        let unchanged = open.workspace
        try next.removeSpace(original.id)
        #expect(pending.space == archive)
        #expect(open.workspace === unchanged)
        #expect(throws: WindowSessionStore.Failure.lastSpace) { try next.removeSpace(archive.id) }
        #expect(try WindowSessionStore(url: url).spaces == [archive])
    }

    @Test func unsupportedWindowVersionsAreLeftUntouched() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for version in [1, 2, 5] {
            let data = Data(#"{"version":\#(version),"windows":[]}"#.utf8)
            try data.write(to: url)
            #expect(throws: WindowSessionStore.Failure.unsupportedVersion) { try WindowSessionStore(url: url) }
            #expect(try Data(contentsOf: url) == data)
        }
    }

    @Test func invalidSpaceReferencesAreRejectedWithoutOverwritingTheDocument() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WindowSessionStore(url: url)
        let session = store.open(UUID(), multiple: false) { _ in }
        store.terminate()
        let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let spaces = try #require(document["spaces"] as? [[String: Any]])
        var unreferenced = try #require(spaces.first)
        unreferenced["id"] = UUID().uuidString
        for invalid in [[], spaces + spaces, [unreferenced]] {
            var changed = document
            changed["spaces"] = invalid
            let bytes = try JSONSerialization.data(withJSONObject: changed)
            try bytes.write(to: url)
            #expect(throws: WindowSessionStore.Failure.invalidSpace) { try WindowSessionStore(url: url) }
            #expect(try Data(contentsOf: url) == bytes)
        }
        #expect(store.spaces == [session.space])
    }

    @Test func invalidEditsAndWriteFailuresLeaveLiveAndSavedStateIntact() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WindowSessionStore(url: url)
        let session = store.open(UUID(), multiple: false) { _ in }
        let original = session.space
        let other = SpaceConfiguration(name: "项目")
        try store.addSpace(other)
        let bytes = try Data(contentsOf: url)
        let workspace = session.workspace
        #expect(throws: WindowSessionStore.Failure.invalidSpace) { try store.addSpace(other) }
        #expect(throws: WindowSessionStore.Failure.invalidSpace) { try store.activate(UUID(), in: session) }
        #expect(throws: WindowSessionStore.Failure.invalidSpace) {
            try store.addSpace(SpaceConfiguration(name: "  "))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        #expect(throws: CocoaError.self) { try store.activate(other.id, in: session) }
        #expect(throws: CocoaError.self) { try store.removeSpace(original.id) }
        #expect(session.workspace === workspace)
        #expect(session.space == original)
        #expect(store.spaces == [original, other])
        #expect(try Data(contentsOf: url) == bytes)
    }
}
