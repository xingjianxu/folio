import XCTest

@MainActor
final class StructuredPreviewUITests: XCTestCase {
    func testNavigateSearchFormatAndInspectInvalidSource() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = [
            "City.json": #"{"places":[{"name":"Lisbon","days":4},{"name":"Kyoto"}],"active":true}"#,
            "Library.xml": #"<library><book shelf="travel"><title>Atlas</title></book></library>"#,
            "Broken.json": #"{"places": [}"#
        ]
        for (name, content) in files {
            try Data(content.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let item = window.outlineRows.staticTexts["City.json"]
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        item.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()

        func shows(_ text: String) -> Bool {
            window.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
                .waitForExistence(timeout: 5)
        }
        let search = window.textFields["structureSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        XCTAssertFalse(window.buttons["editText"].exists)
        window.buttons["structureBranch.1"].click()
        window.buttons["structureBranch.2"].click()
        let first = window.staticTexts["structureValue.3"]
        XCTAssertTrue(first.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(first.value as? String, "\"Lisbon\"")
        XCTAssertTrue(first.isHittable)
        XCTAssertLessThanOrEqual(window.staticTexts["structureKey.1"].frame.height, 20)
        captureWindow(window, named: "T232 JSON 展开对象和数组")
        search.click()
        search.typeText("kyoto")
        XCTAssertTrue(window.staticTexts["structureValue.6"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(window.staticTexts["structureValue.6"].isHittable)
        XCTAssertFalse(first.exists)
        captureWindow(window, named: "T232 搜索自动展开另一条路径")
        search.typeText("xyz")
        XCTAssertTrue(window.staticTexts["structureEmpty"].waitForExistence(timeout: 4))
        window.buttons["structureClear"].click()
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        window.radioButtons["格式化"].click()
        XCTAssertTrue(shows("{\n  \"places\": ["), window.debugDescription)
        XCTAssertFalse(window.buttons["editText"].exists)
        captureWindow(window, named: "T232 格式化 JSON")
        window.radioButtons["源码"].click()
        XCTAssertTrue(shows(try XCTUnwrap(files["City.json"])))

        window.buttons["gridItem.Library.xml"].click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        window.buttons["structureBranch.1"].click()
        XCTAssertTrue(window.staticTexts["structureValue.3"].waitForExistence(timeout: 5))
        XCTAssertEqual(window.staticTexts["structureValue.3"].value as? String, "Atlas")
        XCTAssertLessThanOrEqual(window.staticTexts["structureKey.2"].frame.height, 20)
        captureWindow(window, named: "T232 XML 元素与属性")
        window.radioButtons["格式化"].click()
        XCTAssertTrue(shows("<library>\n"), window.debugDescription)
        captureWindow(window, named: "T232 格式化 XML")

        window.buttons["gridItem.Broken.json"].click()
        XCTAssertTrue(window.staticTexts["structureFailure"].waitForExistence(timeout: 5), window.debugDescription)
        captureWindow(window, named: "T232 无效结构提示")
        window.buttons["structureShowSource"].click()
        XCTAssertTrue(shows(try XCTUnwrap(files["Broken.json"])))
        XCTAssertTrue(window.descendants(matching: .any)["sourceEncoding"].firstMatch.exists)
        captureWindow(window, named: "T232 无效 JSON 仍可查看源码")
        for (name, content) in files {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(content.utf8))
        }
    }
}
