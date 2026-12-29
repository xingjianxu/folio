import Foundation
import Testing
@testable import Folio

@MainActor
struct PathCompletionTests {
    private func folder(_ path: String, instance: String = "fixture") -> BrowserLocation {
        var location = FolioLocation()
        location.source.instanceID = instance
        location.source.sourceID = "local"
        location.address.local.kind = .directory
        location.address.local.path = Data(path.utf8)
        return BrowserLocation(location)
    }

    @Test func environmentUsesTheVerifiedInstanceAndTheCurrentPane() throws {
        let current = folder("/start/Pane A")
        let source = try #require(current.fileLocation?.source)
        let env = PathEnvironment(source: source, home: "/fixture/Home Folder")
        for token in ["~", "$HOME", "${HOME}"] {
            #expect(BreadcrumbPath.resolve(token + "/A B", from: current, environment: env)
                    == folder("/fixture/Home Folder/A B"))
        }
        for token in ["$PWD", "${PWD}"] {
            #expect(BreadcrumbPath.resolve(token + "/A B", from: current, environment: env)
                    == folder("/start/Pane A/A B"))
            #expect(BreadcrumbPath.resolve(token + "/A B", from: folder("/"), environment: env)
                    == folder("/A B"))
        }
        for text in ["$HOME", "$PWD/x", "~"] {
            #expect(BreadcrumbPath.resolve(text, from: current) == nil)
            #expect(BreadcrumbPath.resolve(text, from: folder("/", instance: "other"), environment: env) == nil)
        }
        for text in ["!touch path", "> delete", "$(pwd)", "$SECRET/value", "$HOMES", "~other", "/bad\0path"] {
            #expect(BreadcrumbPath.resolve(text, from: current, environment: env) == nil)
        }
        #expect(BreadcrumbPath.resolve("/$HOME/!command ", from: current, environment: env)
                == folder("/$HOME/!command "))
    }

    @Test func completedFolderPreservesTheOriginalBytesWhenEnteringAChild() throws {
        let root = folder("/")
        let bytes = Data([47, 255])
        let raw = try #require(root.replacingPath(bytes))
        let displayed = BreadcrumbPath(location: raw).text
        let resolved = BreadcrumbPath.resolve(displayed + "/A", from: root, completed: raw)
        #expect(resolved?.fileLocation?.address.local.path == bytes + Data("/A".utf8))
        let request = try #require(PathCompletion(draft: displayed + "/A", destination: resolved, current: root))
        #expect(request.parent == raw)
        #expect(request.prefix == "A")
        #expect(BreadcrumbPath.resolve("/other", from: root, completed: raw) == folder("/other"))
    }

    @Test func sampleCompletionStaysWithinTheSpecifiedParent() async throws {
        let current = SampleDirectorySource.root
        let request = try #require(PathCompletion(draft: "/设计项目/画册/内", destination: nil, current: current))
        #expect(try await request.matches(using: nil).map(\.location) == [SampleDirectorySource.pages])
        #expect(PathCompletion(draft: "/unknown/", destination: nil, current: current) == nil)
        #expect(PathCompletion(draft: "$BAD/", destination: nil, current: folder("/")) == nil)
    }

    @Test func pathSuggestionsExcludeFilesOtherSourcesAndSubstringMatchesAcrossPages() async throws {
        let client = Pages()
        let current = folder("/start")
        let query = try #require(PathCompletion(draft: "/start/des", destination: folder("/start/des"),
                                                current: current))
        let matches = try await query.matches(using: client)
        #expect(matches.map(\.location) == [folder("/start/Design Drafts")])
        #expect(client.requests.map(\.window.offset) == [0, Int64(DirectoryWindow.size)])
        #expect(client.requests.last?.window.expectedVersion == 1)
        #expect(client.requests.allSatisfy { $0.query.text == "des" && $0.location == current.fileLocation })

        let siblingQuery = PathCompletion(siblingsOf: try #require(matches.first))
        #expect(try await siblingQuery.matches(using: client).map(\.name) == ["Other design"])
        client.foreign = true
        await #expect(throws: DirectoryFailure.self) { try await query.matches(using: client) }
        client.foreign = false
        client.stale = true
        await #expect(throws: DirectoryFailure.self) { try await query.matches(using: client) }
    }

    @Test func ancestorSiblingsUseItsParentAndExcludeTheAncestorAcrossPages() async throws {
        let client = Pages()
        let path = BreadcrumbPath(location: folder("/start/Design Drafts/Inside"))
        let ancestor = try #require(path.components.dropLast().last)
        let siblings = try await PathCompletion(siblingsOf: ancestor).matches(using: client)
        #expect(siblings.map(\.location) == [folder("/start/Other design")])
        #expect(client.requests.map(\.window.offset) == [0, Int64(DirectoryWindow.size)])
        #expect(client.requests.allSatisfy { $0.location == folder("/start").fileLocation && $0.query.text.isEmpty })
    }

    @Test func cancellingCompletionDropsThePendingPageAndStopsPaging() async throws {
        let client = Pages()
        let current = folder("/start")
        let request = try #require(PathCompletion(draft: "/start/", destination: current, current: current))
        client.onReply = { withUnsafeCurrentTask { $0?.cancel() } }
        let pending = Task { try await request.matches(using: client) }
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(client.requests.count == 1)
    }

    @Test func siblingChoicesCoverAllPagesAndOnlyReuseStableNames() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Skip.txt"]) { browser, folder in
            let files = FileManager.default
            let client = try #require(browser.localFiles)
            let location = try #require(browser.visibleItems.compactMap(\.destination).first)
            let current = try #require(BreadcrumbPath(location: location).components.last)
            let directories = SiblingDirectories()
            let count = DirectoryWindow.size + 9
            for index in 0..<count {
                try files.createDirectory(at: folder.appending(path: "Peer \(index)"), withIntermediateDirectories: false)
            }
            let first = try await directories.load(for: current, using: client)
            #expect(first.map(\.place.name) == (0..<count).map { "Peer \($0)" })
            let peer = try #require(first.first)
            let others = try await directories.load(for: peer.place, using: client)
            #expect(others.count == count)
            #expect(!others.contains { $0.id == peer.id })
            #expect(others.contains { $0.id == current.id })

            let request = PathCompletion(siblingsOf: current)
            #expect(try await request.choices(using: client).reusable)
            try files.createDirectory(at: folder.appending(path: "Photos.localized"), withIntermediateDirectories: false)
            let localized = try await request.choices(using: client)
            #expect(!localized.reusable)
            #expect(localized.items.count == count + 1)
        }
    }

    @Test func siblingCacheRejectsOtherSourcesRevokedAccessAndReplacedFolders() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let files = FileManager.default
            let client = try #require(browser.localFiles)
            let location = try #require(browser.visibleItems.compactMap(\.destination).first)
            let current = try #require(BreadcrumbPath(location: location).components.last)
            let directories = SiblingDirectories()
            let peer = folder.appending(path: "Peer")
            try files.createDirectory(at: peer, withIntermediateDirectories: false)
            let initial = try await directories.load(for: current, using: client)
            let choice = try #require(initial.first)
            let foreign = FolioContext(dataDirectory: folder.deletingLastPathComponent().appending(path: "other"))
            await #expect(throws: DirectoryFailure.self) {
                try await directories.load(for: current, using: LocalDirectorySource(context: foreign))
            }
            try files.setAttributes([.posixPermissions: 0o100], ofItemAtPath: folder.path)
            defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            await #expect(throws: DirectoryFailure.self) { try await directories.load(for: current, using: client) }
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try files.moveItem(at: peer, to: folder.appending(path: "Moved"))
            try files.createDirectory(at: peer, withIntermediateDirectories: false)

            let before = browser.currentLocation
            browser.navigate(to: choice.place.location, expecting: try SavedResource(choice.resource))
            await browser.loadPending()
            #expect(browser.currentLocation == before)
            #expect(browser.errorMessage != nil)
            let fresh = try await directories.load(for: current, using: client)
            #expect(fresh.map(\.place.name) == ["Moved", "Peer"])
            #expect(fresh.last?.resource.id != choice.resource.id)
        }
    }

    private final class Pages: DirectoryEventClient {
        var requests: [DirectoryPageQuery] = []
        var stale = false
        var foreign = false
        var onReply: (() -> Void)?

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            let location = try #require(query.location?.fileLocation)
            return try await firstWindow(query, at: location)
        }

        func page(for request: DirectoryPageQuery) async throws -> FolioDirectoryPage {
            requests.append(request)
            var page = FolioDirectoryPage()
            page.directory.id.source = request.location.source
            page.directory.id.objectID = "root"
            page.directory.address = request.location.address
            page.version = stale && request.window.offset > 0 ? 2 : 1
            page.offset = request.window.offset
            page.total = Int64(DirectoryWindow.size + 2)
            let start = Int(page.offset)
            for index in start..<min(start + Int(request.window.limit), Int(page.total)) {
                var entry = FolioDirectoryEntry()
                entry.resource.id.source = request.location.source
                entry.resource.id.objectID = String(index)
                let name: String
                switch index {
                case 0 where foreign:
                    name = "Design Foreign"
                    entry.resource.id.source.instanceID = "other"
                case DirectoryWindow.size: name = "Other design"
                case DirectoryWindow.size + 1: name = "Design Drafts"
                default: name = "Design File \(index)"
                }
                entry.resource.displayName = name
                entry.resource.address.local.kind = (index == 0 && foreign) || index >= DirectoryWindow.size ? .directory : .file
                entry.resource.address.local.path = Data(("/start/" + name).utf8)
                page.entries.append(entry)
            }
            onReply?()
            return page
        }

        func observe(_ location: FolioLocation, after cursor: FolioEventCursor,
                     receive: (DirectoryChange) async throws -> Bool) async throws {
            Issue.record("Completion must not subscribe to events.")
        }
    }
}
