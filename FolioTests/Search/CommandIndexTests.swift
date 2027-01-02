import Foundation
import Testing
@testable import Folio

@MainActor
struct CommandIndexTests {
    @Test func commandIndexHandlesLargeIndexCachesDirectoryFilterAndSkipsNullRows() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "cmd-idx-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "workspace")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("*.log\n".utf8).write(to: folder.appending(path: ".gitignore"))

        let visibleA = folder.appending(path: "alpha-match.txt")
        let visibleB = folder.appending(path: "alpha-second.txt")
        let ignored = folder.appending(path: "alpha-hidden.log")
        let sub = folder.appending(path: "alpha-dir")
        try files.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: visibleA)
        try Data("b".utf8).write(to: visibleB)
        try Data("c".utf8).write(to: ignored)

        let dataDir = root.appending(path: "data")
        let context = FolioContext(dataDirectory: dataDir)
        let store = context.information
        var scope = FolioIndexSettingsSetScope()
        scope.path = LocalFiles.path(of: folder)
        scope.level = .l1
        _ = try await store.updateIndex(.paused(true))
        _ = try await store.updateIndex(.setScope(scope))

        let db = try CatalogDatabase(dataDir.appending(path: "index.sqlite3"))
        try db.execute("CREATE TABLE IF NOT EXISTS docs (id INTEGER PRIMARY KEY, path BLOB UNIQUE, name TEXT, version TEXT, attrs BLOB)", cache: false)
        try db.execute("CREATE INDEX IF NOT EXISTS idx_docs_name ON docs(name COLLATE NOCASE)", cache: false)
        try db.execute("CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(name, path, media, body, tokenize='trigram')", cache: false)
        try db.execute("PRAGMA user_version = 2", cache: false)
        try db.transaction {
            for i in 0..<10_000 {
                let name = "entry-\(i).dat"
                try db.execute(
                    "INSERT INTO docs(path, name, version, attrs) VALUES (?, ?, ?, ?)",
                    [.blob(Data("\(folder.path)/\(name)".utf8)), .text(name), .text("0:0:0:0:0:0:0"), .blob(Data("{}".utf8))]
                )
            }
            for url in [visibleA, visibleB, ignored, sub] {
                let version = try LocalFiles.version(at: url)
                try db.execute(
                    "INSERT INTO docs(path, name, version, attrs) VALUES (?, ?, ?, ?)",
                    [.blob(LocalFiles.path(of: url)), .text(url.lastPathComponent), .text(version), .blob(Data("{}".utf8))]
                )
            }
            // SQL NULL rows must be skipped without crashing.
            try db.execute(
                "INSERT INTO docs(path, name, version, attrs) VALUES (?, ?, ?, ?)",
                [.null, .null, .null, .null]
            )
            try db.execute(
                "INSERT INTO docs(path, name, version, attrs) VALUES (?, ?, ?, ?)",
                [.blob(Data("\(folder.path)/alpha-null.txt".utf8)), .null, .null, .null]
            )
        }

        var visibility = VisibilitySettings()
        visibility.respectGitignore = true
        let results = try await store.commandMatches(CommandQuery("alpha"), visibility: visibility, showHidden: false)
        #expect(Set(results.map(\.displayName)) == ["alpha-match.txt", "alpha-second.txt", "alpha-dir"])

        let folderOnly = try await store.commandMatches(CommandQuery("/alpha"), visibility: visibility, showHidden: false)
        #expect(folderOnly.map(\.displayName) == ["alpha-dir"])

        let withHidden = try await store.commandMatches(CommandQuery("alpha"), visibility: visibility, showHidden: true)
        #expect(withHidden.map(\.displayName).contains("alpha-hidden.log"))
    }
}
