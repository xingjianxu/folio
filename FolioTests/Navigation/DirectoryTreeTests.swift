import Foundation
import Testing
@testable import Folio

@MainActor
struct DirectoryTreeTests {
    private final class Client: DirectoryEventClient {
        var requests: [DirectoryPageQuery] = []
        var beforeReply: (() async throws -> Void)?
        var filler = 0
        var addedFolder: String?
        var version: UInt64 = 1

        func location(_ path: String, instance: String = "test") -> BrowserLocation {
            var value = FolioLocation()
            value.source.instanceID = instance
            value.source.sourceID = "local"
            value.address.local.kind = .directory
            value.address.local.path = Data(path.utf8)
            return BrowserLocation(value)
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            let target = try #require(query.location?.fileLocation)
            return try await firstWindow(query, at: target)
        }

        func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                     receive: (DirectoryChange) async throws -> Bool) async throws {
            Issue.record("Opening a branch must not subscribe to subtrees")
        }

        func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
            requests.append(request)
            let path = String(decoding: request.location.address.local.path, as: UTF8.self)
            var page = FolioDirectoryPage()
            page.directory.id.source = request.location.source
            page.directory.id.objectID = path
            page.directory.address = request.location.address
            page.eventCursor.streamID = Data(repeating: 1, count: 16)
            page.eventCursor.sequence = 0
            page.version = version
            page.offset = request.window.offset

            func entry(_ name: String) -> FolioDirectoryEntry {
                var entry = FolioDirectoryEntry()
                entry.resource.id.source = request.location.source
                entry.resource.id.objectID = path + "/" + name
                entry.resource.displayName = name
                entry.resource.address.local.path = Data((path + "/" + name).utf8)
                entry.resource.address.local.kind = .directory
                return entry
            }

            var entries = (0..<filler).map { index in
                var file = entry("file\(index)")
                file.resource.address.local.kind = .file
                return file
            }
            if path == "/root" {
                entries.append(entry("child"))
                if let addedFolder { entries.append(entry(addedFolder)) }
            } else if path == "/root/child" {
                var link = entry("loop")
                link.resource.address.local.kind = .symlink
                var alias = entry("alias")
                alias.resource.id.objectID = "/root"
                entries += [link, alias, entry("nested")]
            }
            page.total = Int64(entries.count)
            page.entries = Array(entries.dropFirst(Int(page.offset)).prefix(Int(request.window.limit)))
            try await beforeReply?()
            return page
        }
    }

    @Test func loadsOnlyExpandedLevelAndRestoresIndependentBranches() async throws {
        let client = Client()
        let first = client.location("/root")
        let second = client.location("/root", instance: "other")
        let tree = DirectoryTree(roots: [first, second, first])
        #expect(tree.roots.map(\.location) == [first, second])
        #expect(client.requests.isEmpty)
        let root = try #require(tree.roots.first)
        await root.expand(using: client)
        #expect(client.requests.map { BrowserLocation($0.location) } == [first])
        let child = try #require(root.children.first)
        #expect(!child.isExpanded && child.children.isEmpty)
        tree.activePaneChanged(to: first)
        #expect(tree.selectedLocation == first)
        tree.setMode(.independent)
        tree.select(child)
        tree.activePaneChanged(to: second)
        await child.expand(using: client)
        #expect(tree.selectedLocation == child.location)
        #expect(child.children.map(\.name) == ["nested"])
        #expect(!child.isLoading && child.errorMessage == nil)
        root.collapse()
        tree.setMode(.followActivePane)
        #expect(tree.selectedLocation == second)
        tree.setRoots([second, first])
        #expect(tree.roots.last === root)
        await root.expand(using: client)
        #expect(root.children.first === child && child.isExpanded)
        #expect(!tree.roots[0].isExpanded)
        #expect(client.requests.map { BrowserLocation($0.location) } == [first, child.location])
    }

    @Test func visibilityMatchesBrowserAndRestoresFilteredBranches() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            for path in [".Secret/Inside", "Flagged", "Ignored", "Draft", "subfolder/Draft", "subfolder/Keep"] {
                try FileManager.default.createDirectory(at: folder.appending(path: path), withIntermediateDirectories: true)
            }
            var flagged = folder.appending(path: "Flagged")
            var values = URLResourceValues()
            values.isHidden = true
            try flagged.setResourceValues(values)
            try Data("Ignored\n".utf8).write(to: folder.appending(path: ".gitignore"))
            browser.retryLoad()
            await browser.loadPending()
            let client = try #require(browser.localFiles)
            let tree = DirectoryTree(roots: [try #require(browser.currentLocation)])
            let root = tree.roots[0]
            await root.expand(using: client)
            @MainActor func sync() async {
                await browser.loadPending()
                await tree.applyVisibility(.init(showsHiddenItems: browser.showsHiddenItems, settings: browser.visibility),
                                           using: client)
                #expect(root.children.map(\.location) == browser.visibleItems.compactMap(\.destination))
            }
            #expect(Set(root.children.map(\.name)) == ["Draft", "Ignored", "subfolder"])
            let sub = try #require(root.children.first { $0.name == "subfolder" })
            await sub.expand(using: client)
            tree.setMode(.independent)
            tree.select(sub)
            var settings = VisibilitySettings()
            settings.respectGitignore = true
            settings.layers = [.init(scope: .directory, target: folder.appending(path: "subfolder").path,
                                     rules: [.init(pattern: "Draft")])]
            browser.applyVisibility(settings)
            await sync()
            #expect(Set(root.children.map(\.name)) == ["Draft", "subfolder"])
            #expect(sub.isExpanded && sub.children.map(\.name) == ["Keep"])
            #expect(tree.selection(in: tree.rows) === sub)
            browser.toggleHiddenItems()
            await sync()
            #expect(Set(root.children.map(\.name)) == [".Secret", "Flagged", "Ignored", "Draft", "subfolder"])
            let secret = try #require(root.children.first { $0.name == ".Secret" })
            await secret.expand(using: client)
            sub.collapse()
            tree.lockRoot(secret)
            browser.toggleHiddenItems()
            await sync()
            #expect(tree.lockedRoot == nil)
            tree.filter = "Inside"
            #expect(tree.rows.isEmpty)
            tree.filter = "Draft"
            #expect(tree.rows.map(\.node.name) == [root.name, "Draft"])
            tree.filter = ""
            tree.activePaneChanged(to: secret.location)
            #expect(await tree.revealActive(using: client) == nil)
            browser.toggleHiddenItems()
            await sync()
            #expect(tree.rows.contains { $0.node === secret })
            #expect(secret.isExpanded && secret.children.map(\.name) == ["Inside"])
            #expect(!sub.isExpanded && sub.children.count == 2)
        }
    }

    @Test func visibilityRefreshKeepsVisibleLockAndRetriesWithoutStaleChildren() async throws {
        let client = Client()
        let tree = DirectoryTree(roots: [client.location("/root")])
        let root = tree.roots[0]
        await root.expand(using: client)
        let child = try #require(root.children.first)
        tree.lockRoot(child)
        await tree.applyVisibility(.init(showsHiddenItems: true), using: client)
        #expect(tree.lockedRoot === child && !child.isExpanded)
        #expect(client.requests.count == 2)
        tree.lockRoot(nil)
        await child.expand(using: client)
        client.beforeReply = { throw DirectoryFailure(.accessDenied) }
        await tree.applyVisibility(.init(), using: client)
        #expect(root.children.isEmpty && root.errorMessage != nil)
        client.beforeReply = nil
        await root.expand(using: client)
        #expect(root.children.first === child && child.isExpanded)
        #expect(child.children.map(\.name) == ["nested"])
        #expect(client.requests.last?.excludeHidden == true)
    }

    @Test func visibilityChangeSupersedesPendingExpansion() async throws {
        let client = Client()
        let tree = DirectoryTree(roots: [client.location("/root")])
        let root = tree.roots[0]
        await tree.applyVisibility(.init(showsHiddenItems: true), using: client)
        client.addedFolder = ".Hidden"
        client.beforeReply = {
            client.beforeReply = nil
            client.addedFolder = nil
            await tree.applyVisibility(.init(), using: client)
        }
        await root.expand(using: client)
        #expect(client.requests.map(\.excludeHidden) == [false, true])
        #expect(root.isExpanded && !root.isLoading && root.errorMessage == nil)
        #expect(root.children.map(\.name) == ["child"])
    }

    @Test func completeSingleLevelIncludesFoldersBeyondTheFirstBlock() async throws {
        let client = Client()
        client.filler = DirectoryWindow.size
        let root = try #require(DirectoryTree(roots: [client.location("/root")]).roots.first)
        await root.expand(using: client)
        #expect(root.children.map(\.name) == ["child"])
        #expect(client.requests.map(\.window.offset) == [0, Int64(DirectoryWindow.size)])
        #expect(client.requests.last?.window.expectedVersion == client.version)
        #expect(client.requests.allSatisfy { $0.location == root.location.fileLocation })
    }

    @Test func deniedAndExpiredResponsesStopLoadingAndAllowRetry() async throws {
        let client = Client()
        let root = try #require(DirectoryTree(roots: [client.location("/root")]).roots.first)
        client.beforeReply = { throw DirectoryFailure(.accessDenied) }
        await root.expand(using: client)
        #expect(root.errorMessage == DirectoryFailure(.accessDenied).message)
        #expect(!root.isLoading && root.children.isEmpty)
        client.filler = DirectoryWindow.size
        client.beforeReply = { client.version += 1 }
        await root.expand(using: client)
        #expect(root.errorMessage == DirectoryFailure(.staleResult).message)
        #expect(!root.isLoading && root.children.isEmpty)
        client.beforeReply = nil
        await root.expand(using: client)
        #expect(root.errorMessage == nil && !root.isLoading)
        #expect(root.children.map(\.name) == ["child"])
    }

    @Test(arguments: [false, true])
    func obsoleteReplyCannotReplaceNewExpansion(failure: Bool) async throws {
        let client = Client()
        let root = try #require(DirectoryTree(roots: [client.location("/root")]).roots.first)
        var replacement: DirectoryTree.Node?
        client.beforeReply = {
            client.beforeReply = nil
            #expect(root.isLoading)
            root.collapse()
            #expect(!root.isLoading)
            await root.expand(using: client)
            replacement = root.children.first
            if failure { throw DirectoryFailure(.accessDenied) }
        }
        await root.expand(using: client)
        #expect(replacement != nil && replacement === root.children.first)
        #expect(!root.isLoading && root.errorMessage == nil)
        #expect(client.requests.count == 2)
    }

    @Test func removedRootDropsPendingChildrenAndStopsPaging() async throws {
        let client = Client()
        client.filler = DirectoryWindow.size
        let tree = DirectoryTree(roots: [client.location("/root")])
        let root = try #require(tree.roots.first)
        client.beforeReply = { tree.setRoots([]) }
        await root.expand(using: client)
        #expect(!root.isLoading && !root.isExpanded)
        #expect(root.children.isEmpty && root.errorMessage == nil)
        #expect(client.requests.count == 1)
    }

    @Test func samplesExpandWithoutAConnectionButLiveRootsNeverFallBack() async throws {
        let live = Client().location("/root")
        let tree = DirectoryTree(roots: [SampleDirectorySource.projects, live])
        let sample = tree.roots[0]
        await sample.expand()
        #expect(sample.children.map(\.location) == [SampleDirectorySource.album])
        let disconnected = tree.roots[1]
        await disconnected.expand()
        #expect(!disconnected.isLoading && disconnected.errorMessage != nil)
        #expect(disconnected.children.isEmpty)
    }

    @Test func revealUsesNearestRootAndPreservesTheOtherPane() async throws {
        let client = Client()
        let root = client.location("/root")
        let other = client.location("/root", instance: "other")
        let tree = DirectoryTree(roots: [client.location("/"), root, other])
        let nested = client.location("/root/child/nested")
        tree.activePaneChanged(to: nested)
        let first = try #require(await tree.revealActive(using: client))
        #expect(first.location == nested && !first.isExpanded)
        #expect(client.requests.map { BrowserLocation($0.location) } == [root, client.location("/root/child")])
        tree.activePaneChanged(to: other)
        let second = await tree.revealActive(using: client)
        #expect(second === tree.roots.last)
        #expect(tree.selectedLocation == other)
        #expect(tree.rows.contains { $0.node === first })
        tree.activePaneChanged(to: nested)
        let again = await tree.revealActive(using: client)
        #expect(again === first && client.requests.count == 2)
    }

    @Test func independentLockAndFilterStayInsideLoadedTree() async throws {
        let client = Client()
        let tree = DirectoryTree(roots: [client.location("/root"), client.location("/elsewhere")])
        let target = client.location("/root/child/nested")
        tree.activePaneChanged(to: target)
        let nested = try #require(await tree.revealActive(using: client))
        let child = try #require(tree.roots[0].children.first)
        tree.setMode(.independent)
        tree.select(child)
        tree.lockRoot(child)
        child.collapse()
        tree.activePaneChanged(to: tree.roots[1].location)
        #expect(await tree.revealActive(using: client) == nil)
        #expect(tree.selectedLocation == child.location)
        tree.filter = "NEST"
        #expect(tree.rows.map(\.node.name) == ["child", "nested"])
        #expect(tree.rows.map(\.depth) == [0, 1])
        tree.filter = ""
        #expect(!child.isExpanded && tree.rows.count == 1)
        tree.activePaneChanged(to: target)
        let located = await tree.revealActive(using: client)
        #expect(located === nested && child.isExpanded)
        #expect(tree.mode == .independent && tree.selectedLocation == target)
        #expect(client.requests.count == 2)
        tree.setRoots([tree.roots[1].location])
        #expect(tree.lockedRoot == nil && tree.rows.count == 1)
    }

    @Test func paneSwitchStopsAnObsoleteRevealAtItsFirstAncestor() async throws {
        let client = Client()
        let root = client.location("/root")
        let tree = DirectoryTree(roots: [root])
        tree.activePaneChanged(to: client.location("/root/child/nested"))
        client.beforeReply = { tree.activePaneChanged(to: root) }
        #expect(await tree.revealActive(using: client) == nil)
        #expect(tree.selectedLocation == root)
        #expect(client.requests.count == 1)
        #expect(tree.rows.count == 2)
    }

    @Test func newActiveFolderRefreshesOnlyTheMissingLevel() async throws {
        let client = Client()
        let root = client.location("/root")
        let tree = DirectoryTree(roots: [root])
        tree.activePaneChanged(to: client.location("/root/child/nested"))
        let existing = try #require(await tree.revealActive(using: client))
        client.addedFolder = "new"
        tree.activePaneChanged(to: client.location("/root/new"))
        let added = try #require(await tree.revealActive(using: client))
        #expect(added.name == "new")
        #expect(tree.rows.contains { $0.node === existing })
        #expect(client.requests.map { BrowserLocation($0.location) } == [root, client.location("/root/child"), root])
    }

    @Test func overlappingRootsHighlightOnlyTheChosenOccurrence() async throws {
        let tree = DirectoryTree(roots: [SampleDirectorySource.projects, SampleDirectorySource.album])
        await tree.roots[0].expand()
        let child = try #require(tree.roots[0].children.first)
        tree.activePaneChanged(to: child.location)
        _ = await tree.revealActive()
        #expect(tree.selection(in: tree.rows) === tree.roots[1])
        tree.setMode(.independent)
        tree.select(child)
        #expect(tree.selection(in: tree.rows) === child)
    }
}
