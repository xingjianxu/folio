#if os(macOS)
import Foundation
import SQLite3
import Testing
@testable import Folio

@MainActor
struct SQLitePreviewTests {
    @Test func ignoresViewsAndGeneratedColumnsAndCapsCells() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Inspect.sqlite"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "Inspect.sqlite" })
            let reference = try SavedResource(#require(item.resource))
            let file = root.appending(path: item.name)
            try Data().write(to: file)
            var db: OpaquePointer?
            try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            let title = String(repeating: "树", count: 100)
            try #require(sqlite3_exec(db, """
                CREATE TABLE Data (title TEXT, width INTEGER GENERATED ALWAYS AS (length(title)) VIRTUAL, body BLOB);
                CREATE VIEW Names AS SELECT title FROM Data;
                INSERT INTO Data(title,body) VALUES ('\(title)',x'0102');
                """, nil, nil, nil) == SQLITE_OK)
            let page = try await SQLitePreview().load(reference, version: Data(), using: localFiles)
            #expect(page.tables == ["Data"])
            #expect(page.columns.map(\.name) == ["title", "body"])
            #expect(page.rows.map(\.values) == [[String(title.prefix(85)) + "…", "BLOB · 2 B"]])
        }
    }

    @Test func galleryAndRestoredPaneUseVersionedReadOnlyPages() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Trips.SQLITE3"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "Trips.SQLITE3" })
            let file = root.appending(path: item.name)
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            try Data().write(to: file)
            var db: OpaquePointer?
            try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            try #require(sqlite3_exec(db, """
                CREATE TABLE Cities (id INTEGER PRIMARY KEY, city TEXT NOT NULL);
                CREATE TABLE Notes (note TEXT);
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 33)
                  INSERT INTO Cities SELECT i, 'Paris ' || i FROM n;
                """, nil, nil, nil) == SQLITE_OK)
            let original = try Data(contentsOf: file)
            let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            for input in [item, nil] {
                guard case .sqlite = try await request.load(item: input, localFiles: localFiles) else {
                    Issue.record("Expected SQLite preview")
                    return
                }
            }
            let snapshot = SQLitePreview.Snapshot()
            let first = try await SQLitePreview().load(reference, version: Data(), using: localFiles, cache: snapshot)
            #expect(first.tables == ["Cities", "Notes"])
            #expect(first.columns.map(\.name) == ["id", "city"])
            #expect(first.columns[0].primaryKey == 1)
            #expect(first.columns[1].declaredType == "TEXT")
            #expect(first.columns[1].notNull)
            #expect(first.rows.count == 32)
            #expect(first.hasNext)
            let next = SQLitePreview(page: 1)
            let second = try await next.load(reference, version: first.version, using: localFiles, cache: snapshot)
            #expect(second.rows.map(\.values) == [["33", "Paris 33"]])
            #expect(!second.hasNext)
            let notes = try await SQLitePreview(table: 1).load(reference, version: first.version, using: localFiles, cache: snapshot)
            #expect(notes.rows.isEmpty)
            do {
                _ = try await next.load(reference, version: Data(), using: localFiles, cache: snapshot)
                Issue.record("Paging without a version succeeded")
            } catch let error as DirectoryFailure {
                #expect(error.code == .invalidRequest)
            }
            #expect(try Data(contentsOf: file) == original)
            #expect(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == modified)
            try #require(sqlite3_exec(db, "INSERT INTO Notes VALUES('new')", nil, nil, nil) == SQLITE_OK)
            do {
                _ = try await next.load(reference, version: first.version, using: localFiles, cache: snapshot)
                Issue.record("Paging across revisions succeeded")
            } catch let error as DirectoryFailure {
                #expect(error.code == .stale)
            }
            let refreshed = try await SQLitePreview().load(reference, version: Data(), using: localFiles)
            #expect(refreshed.version != first.version)
        }
    }
}
#endif
