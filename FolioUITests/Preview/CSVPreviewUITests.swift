import XCTest

@MainActor
final class CSVPreviewUITests: XCTestCase {
    func testReadOnlyTableSortFilterAndSource() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = [
            "Trips.csv": "City,Notes,Days\r\n\"Paris, FR\",\"Art\nMusic\",10\r\nKyoto,=1+2,2\r\nRome",
            "Large.tsv": "City\tDays\n" + String(repeating: "Boston\t7\n", count: 20000),
            "Broken.csv": "City\n\"Open"
        ]
        for (name, content) in files {
            try Data(content.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let item = window.outlineRows.staticTexts["Trips.csv"]
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        item.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()

        let filter = window.textFields["csvFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        XCTAssertFalse(window.buttons["editText"].exists)
        let paris = window.staticTexts["csvCell.1.0"]
        let kyoto = window.staticTexts["csvCell.2.0"]
        let notes = window.staticTexts["csvCell.1.1"]
        XCTAssertEqual(paris.value as? String, "Paris, FR")
        XCTAssertEqual(notes.value as? String, "Art\nMusic")
        XCTAssertGreaterThan(notes.frame.height, paris.frame.height)
        XCTAssertEqual(window.staticTexts["csvCell.2.1"].value as? String, "=1+2")
        XCTAssertTrue(window.staticTexts["csvCell.3.0"].exists)
        captureWindow(window, named: "T233 引号换行、公式原文与缺列")

        let days = window.buttons["csvColumn.2"]
        XCTAssertTrue(days.isHittable)
        days.click()
        XCTAssertLessThan(kyoto.frame.minY, paris.frame.minY)
        captureWindow(window, named: "T233 按天数升序")
        days.click()
        XCTAssertLessThan(paris.frame.minY, kyoto.frame.minY)
        filter.click()
        filter.typeText("music")
        XCTAssertTrue(paris.exists)
        XCTAssertFalse(kyoto.exists)
        captureWindow(window, named: "T233 过滤多行字段")
        filter.typeText("xyz")
        XCTAssertTrue(window.staticTexts["csvEmpty"].waitForExistence(timeout: 4))
        window.buttons["csvClear"].click()
        XCTAssertTrue(kyoto.waitForExistence(timeout: 4))
        days.click()
        XCTAssertLessThan(paris.frame.minY, kyoto.frame.minY)
        XCTAssertLessThan(kyoto.frame.minY, window.staticTexts["csvCell.3.0"].frame.minY)
        window.checkBoxes["csvHeader"].click()
        XCTAssertEqual(window.staticTexts["csvCell.0.0"].value as? String, "City")

        window.buttons["gridItem.Large.tsv"].click()
        let limit = window.staticTexts["仅显示前 \(4096.formatted()) 条完整记录"]
        XCTAssertTrue(limit.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertEqual(paris.value as? String, "Boston")
        XCTAssertEqual(notes.value as? String, "7")
        captureWindow(window, named: "T233 大型 TSV 只显示完整记录")

        window.buttons["gridItem.Broken.csv"].click()
        XCTAssertTrue(window.staticTexts["csvFailure"].waitForExistence(timeout: 5))
        captureWindow(window, named: "T233 引号未闭合提示")
        window.radioButtons["源码"].click()
        let source = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "City\n\"Open"))
        XCTAssertTrue(source.firstMatch.waitForExistence(timeout: 5))
        captureWindow(window, named: "T233 引号未闭合时查看源码")
        for (name, content) in files {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(content.utf8))
        }
    }
}
