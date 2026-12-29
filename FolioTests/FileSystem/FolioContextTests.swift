import Foundation
import Testing
@testable import Folio

@MainActor
struct FolioContextTests {
    @Test func nativeLibraryAndPreferencesAreIsolated() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let sibling = root.appending(path: "sibling")
        let data = root.appending(path: "FolioNative")
        try files.createDirectory(at: sibling, withIntermediateDirectories: true)
        let sentinel = sibling.appending(path: "do-not-modify")
        try Data([1, 2, 3]).write(to: sentinel)
        let first = FolioContext(dataDirectory: data)
        let reopened = FolioContext(dataDirectory: data)
        let other = FolioContext(dataDirectory: root.appending(path: "other"))
        #expect(first.source == reopened.source)
        #expect(first.source != other.source)
        #expect(try Data(contentsOf: sentinel) == Data([1, 2, 3]))
        #expect(try files.contentsOfDirectory(atPath: sibling.path) == ["do-not-modify"])
        #expect(FolioConfiguration.defaults !== UserDefaults.standard)
    }

    @Test func buildContainsOneApplicationAndNoLoginAgent() throws {
        let root = Bundle.main.bundleURL.appending(path: "Contents")
        let files = FileManager.default
        let executables = try files.contentsOfDirectory(atPath: root.appending(path: "MacOS").path)
        #expect(executables.filter { !$0.hasSuffix(".dylib") } == ["Folio"])
        for folder in ["Library/LaunchAgents", "Helpers"] {
            let path = root.appending(path: folder).path
            if files.fileExists(atPath: path) {
                #expect(try files.contentsOfDirectory(atPath: path).isEmpty)
            }
        }
    }

    @Test func directorySelectionsExpireAfterContentsChange() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.txt"]) { browser, folder in
            let context = try #require(browser.localFiles?.context)
            let query = DirectoryQuery(location: nil, ascending: true, text: "", locate: false)
            let request = query.request(at: context.initialLocation, offset: 0, limit: 1)
            let result = try await context.page(request)
            var selection = FolioResultSelection()
            selection.directoryID = result.directory.id
            selection.version = result.version
            selection.total = result.total
            #expect(try await context.resolve(selection).count == 2)
            try Data().write(to: folder.appending(path: "B.txt"))
            await #expect(throws: DirectoryFailure.self) { try await context.resolve(selection) }
            var foreign = request
            foreign.location.source.instanceID = "other"
            await #expect(throws: DirectoryFailure.self) { try await context.page(foreign) }
        }
    }
}

extension FolioContextTests {
    @Test func localVisibilityDepthAndSizeRespectTheOriginalSpelling() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["doc.txt", "build.log"]) { browser, folder in
            let files = FileManager.default
            let source = try #require(browser.localFiles)
            let initial = source.context.initialLocation
            try Data("*.log\n".utf8).write(to: folder.appending(path: ".gitignore"))
            let nested = folder.appending(path: "subfolder/nested.TXT")
            try Data("original".utf8).write(to: nested)
            try files.createSymbolicLink(at: folder.appending(path: "alias"), withDestinationURL: folder)

            var request = DirectoryQuery(location: nil, ascending: true, text: "", locate: false,
                                         excludeHidden: true).request(at: initial, offset: 0, limit: 128)
            request.visibility.respectGitignore = true
            let page = try await source.context.page(request)
            #expect(page.entries.map(\.resource.displayName) == ["alias", "doc.txt", "subfolder"])
            #expect(page.hiddenCount == 2)

            var walk = FlatDirectoryQuery()
            walk.location = initial
            walk.fileExtensions = ["txt"]
            walk.maxDepth = 2
            var rows: [FolioResource] = []
            try await source.listFlat(walk) { batch in
                try batch.validate(for: walk)
                rows += batch.entries
                return true
            }
            #expect(rows.map(\.displayName) == ["doc.txt", "nested.TXT"])
            #expect(rows.last?.address.local.path == LocalFiles.path(of: nested))

            var size = DirectorySizeQuery()
            size.location = initial
            size.policy = .manual
            #expect(try await source.measureDirectory(size) == nil)
            size.refresh = true
            let result = try #require(try await source.measureDirectory(size))
            #expect(result.directoryCount == 1)
            #expect(result.fileCount == 5)
        }
    }

    @Test func droppedSelectionRowsDoNotReappearWhenPaging() async throws {
        let names = (0..<260).map { "file-\($0).txt" }
        try await LocalBrowserFixture.withBrowser(files: names) { browser, _ in
            let context = try #require(browser.localFiles?.context)
            let query = DirectoryQuery(location: nil, ascending: true, text: "txt", locate: false)
            var request = query.request(at: context.initialLocation, offset: 0, limit: 32)
            request.query.skipFolders = false
            let first = try await context.page(request)
            var selected = FolioResultSelection()
            selected.directoryID = first.directory.id
            selected.version = first.version
            selected.total = first.total
            selected.excludedRows = [0, 129, 259]
            let rows = try await context.resolve(selected)
            #expect(rows.count == 257)
            #expect(rows.map { String(decoding: $0.address.local.path, as: UTF8.self) }
                .allSatisfy { !$0.hasSuffix("/file-129.txt") })
            request.order = .descending
            request.window.expectedVersion = first.version
            await #expect(throws: DirectoryFailure.self) { try await context.page(request) }
        }
    }
}
