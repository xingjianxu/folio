import SQLite3
import XCTest

@MainActor
final class SQLitePreviewUITests: XCTestCase {
    func testReadOnlySchemaTableSelectionAndPaging() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Trips.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE Cities (id INTEGER PRIMARY KEY, city TEXT NOT NULL, days INTEGER);
            CREATE TABLE Notes (note TEXT);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 33)
              INSERT INTO Cities SELECT i, 'Paris ' || i, i*2 FROM n;
            INSERT INTO Notes VALUES ('Summer');
            """, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        let original = try Data(contentsOf: file)
        try Data("invalid".utf8).write(to: fixture.directory.appending(path: "Broken.db"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let item = window.outlineRows.staticTexts["Trips.sqlite"]
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        item.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()

        let previous = window.buttons["sqlitePrevious"]
        let next = window.buttons["sqliteNext"]
        let first = window.staticTexts["sqliteCell.0.1"]
        XCTAssertTrue(first.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        XCTAssertFalse(window.buttons["editText"].exists)
        XCTAssertFalse(previous.isEnabled)
        XCTAssertEqual(first.value as? String, "Paris 1")
        captureWindow(window, named: "T236 SQLite 只读数据")
        next.click()
        XCTAssertTrue(window.staticTexts["Paris 33"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(next.isEnabled)
        captureWindow(window, named: "T236 末页")
        previous.click()
        XCTAssertTrue(window.staticTexts["Paris 1"].waitForExistence(timeout: 5))
        window.radioButtons["结构"].click()
        XCTAssertEqual(first.value as? String, "INTEGER")
        XCTAssertEqual(window.staticTexts["sqliteCell.1.3"].value as? String, "是")
        captureWindow(window, named: "T236 字段、类型、主键和非空")
        window.radioButtons["数据"].click()
        window.menuButtons["sqliteTables"].click()
        app.menuItems["Notes"].click()
        XCTAssertTrue(window.staticTexts["Summer"].waitForExistence(timeout: 5))
        XCTAssertFalse(previous.isEnabled)
        XCTAssertFalse(next.isEnabled)
        captureWindow(window, named: "T236 切换数据表")
        window.buttons["gridItem.Broken.db"].click()
        XCTAssertTrue(window.staticTexts["sqliteFailure"].waitForExistence(timeout: 5))
        XCTAssertFalse(window.staticTexts["Summer"].exists)
        captureWindow(window, named: "T236 无效数据库")
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted(),
                       ["Broken.db", "Trips.sqlite"])
    }
}
