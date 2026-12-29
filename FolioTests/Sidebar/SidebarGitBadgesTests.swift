import Foundation
import Testing
@testable import Folio

@MainActor
struct SidebarGitBadgesTests {
    private final class Client: GitBadgeClient {
        var batches: [[FolioLocation]] = []
        var reply: ([FolioLocation]) async throws -> [SidebarGitBadge?] = { $0.map { _ in .clean } }

        func gitBadges(_ locations: [FolioLocation]) async throws -> [SidebarGitBadge?] {
            batches.append(locations)
            return try await reply(locations)
        }
    }

    private func location(_ path: String, source: String = "local") -> BrowserLocation {
        var value = FolioLocation()
        value.source.instanceID = "test"
        value.source.sourceID = source
        value.address.local.kind = .directory
        value.address.local.path = Data(path.utf8)
        return BrowserLocation(value)
    }

    @Test func visibleBatchesDeduplicateOverlappingRootsAndExcludeSamplesAndOtherSources() async {
        let badges = SidebarGitBadges()
        let client = Client()
        let project = location("/0")
        let remote = location("/0", source: "remote")
        badges.visible = [UUID(): project, UUID(): remote, UUID(): BrowserLocation(id: "sample")]
        for n in 0..<65 { badges.visible[UUID()] = location("/\(n)") }
        await badges.refresh(using: client)
        #expect(client.batches.map(\.count) == [64, 1])
        #expect(badges[project] == .clean)
        #expect(badges[remote] == nil)
        badges.visible.removeAll()
        await badges.refresh(using: client)
        #expect(badges[project] == nil)
    }

    @Test func cancelledRefreshCannotPublishLateStatus() async {
        let badges = SidebarGitBadges()
        let client = Client()
        let project = location("/project")
        badges.visible = [UUID(): project]
        await badges.refresh(using: client)
        client.reply = { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return [.dirty]
        }
        await Task { await badges.refresh(using: client) }.value
        #expect(badges[project] == .clean)
    }

    @Test func failedOrMismatchedRepliesHideBadgesWithoutChangingSelection() async {
        let badges = SidebarGitBadges()
        let client = Client()
        let project = location("/project")
        let tree = DirectoryTree(roots: [project])
        tree.activePaneChanged(to: project)
        badges.visible = [UUID(): project]
        client.reply = { _ in [.dirty] }
        await badges.refresh(using: client)
        #expect(badges[project] == .dirty)
        client.reply = { _ in throw DirectoryFailure(.unsupported) }
        await badges.refresh(using: client)
        #expect(badges[project] == nil)
        client.reply = { _ in [.clean, .dirty] }
        await badges.refresh(using: client)
        #expect(badges[project] == nil)
        #expect(tree.selectedLocation == project)
        #expect(tree.roots.first?.errorMessage == nil)
    }
}

extension SidebarGitBadgesTests {
    @Test func nativeWorktreeStatusReflectsUntrackedFilesWithoutUpdatingIndex() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let project = folder.appending(path: "Project")
        for path in [".git/refs/heads", ".git/objects", "Assets", "Empty"] {
            try files.createDirectory(at: project.appending(path: path), withIntermediateDirectories: true)
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: project.appending(path: ".git/HEAD"))
        let context = FolioContext(dataDirectory: folder.appending(path: "data"), initialDirectory: project)
        let local = LocalDirectorySource(context: context)
        let locations = ["", "Assets", "Empty"].map { child in
            var location = context.initialLocation
            location.address.local.path = LocalFiles.path(of: child.isEmpty ? project : project.appending(path: child))
            return location
        }
        #expect(try await local.gitBadges(locations) == [.clean, nil, nil])
        let file = project.appending(path: "Assets/Notes.txt")
        try Data("test".utf8).write(to: file)
        #expect(try await local.gitBadges(locations) == [.dirty, .dirty, nil])
        try files.removeItem(at: file)
        #expect(try await local.gitBadges(locations) == [.clean, nil, nil])
        #expect(!files.fileExists(atPath: project.appending(path: ".git/index").path))
    }
}

extension SidebarGitBadgesTests {
    @Test func nativeIgnoreMatchesParentAndNestedRulesAndFallsBackOutsideRepository() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let nested = root.appending(path: "Assets")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("Assets/*.draft\n".utf8).write(to: root.appending(path: ".gitignore"))
        try Data("!approved.draft\n*.tmp\n".utf8).write(to: nested.appending(path: ".gitignore"))
        #expect(WorktreeIgnore(root) == nil)
        for path in [".git/refs/heads", ".git/objects"] {
            try files.createDirectory(at: root.appending(path: path), withIntermediateDirectories: true)
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: root.appending(path: ".git/HEAD"))
        let ignores = try #require(WorktreeIgnore(nested))
        #expect(ignores.contains("text.draft"))
        #expect(ignores.contains("paper.tmp"))
        #expect(!ignores.contains("approved.draft"))
        #expect(!ignores.contains("readme.md"))
    }
}
