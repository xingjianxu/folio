import SQLite3
import XCTest

extension LiveBrowserFixture {
    func seedLibrary(_ data: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: data).write(to: self.data.appending(path: "metadata-fixture.json"))
    }

    func seedBoardProject() throws {
        try seedLibrary(["project": "图鉴", "fields": [
            ["key": "status", "title": "项目状态", "type": "single_select", "project": true, "options": ["待审", "定稿"]],
            ["key": "review", "title": "审核", "type": "single_select", "project": true, "options": ["通过"], "readOnly": true]
        ]])
    }

    /// A competing SQLite writer makes the attempted edit fail without
    /// manipulating app state or altering the fixture's existing definitions.
    func withLockedLibrary(_ edit: () -> Void) throws {
        var db: OpaquePointer?
        let status = sqlite3_open_v2(data.appending(path: "library.sqlite3").path, &db, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(db) }
        XCTAssertEqual(status, SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
        edit()
    }
}
