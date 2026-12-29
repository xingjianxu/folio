import XCTest

final class IndexSettingsUITests: XCTestCase {
    @MainActor
    func testLiveSettingsConfirmL3AndRemoveOnlyIndex() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Keep.txt")
        try Data("index settings fixture".utf8).write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.outlineRows.staticTexts["Keep.txt"].waitForExistence(timeout: 7))

        app.typeKey(",", modifierFlags: .command)
        let addID = "index-settings-add"
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 7), app.debugDescription)
        window.selectSettingsPage("索引")
        XCTAssertTrue(window.buttons[addID].waitForExistence(timeout: 7), window.debugDescription)
        let noDirectories = window.staticTexts["index-settings-no-directories"]
        XCTAssertTrue(noDirectories.waitForExistence(timeout: 7), window.debugDescription)
        let directory = window.textFields["index-settings-directory"]
        directory.click()
        directory.typeText(fixture.directory.path)
        window.radioButtons["排除项"].click()
        let exclusion = window.textFields["index-settings-exclusion"]
        exclusion.click()
        exclusion.typeText("cache")
        window.radioButtons["资源限制"].click()
        XCTAssertTrue(window.buttons["应用资源设置"].exists)
        window.selectSettingsPage("通用")
        window.selectSettingsPage("索引")
        window.radioButtons["排除项"].click()
        XCTAssertEqual(exclusion.value as? String, "cache")
        window.radioButtons["目录"].click()
        XCTAssertEqual(directory.value as? String, fixture.directory.path)

        let level = window.popUpButtons["index-settings-level"]
        XCTAssertTrue(level.exists, window.debugDescription)
        level.click()
        app.menuItems["L3 · 全文和代码"].click()
        window.buttons[addID].click()
        let enable = app.buttons["开启 L3"]
        XCTAssertTrue(enable.waitForExistence(timeout: 5), app.debugDescription)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "T196 开启 L3 前确认目录"
        preview.lifetime = .keepAlways
        add(preview)
        let confirmationShowsPath = app.staticTexts.allElementsBoundByIndex.contains { text in
            text.label.contains(fixture.directory.path) || (text.value as? String)?.contains(fixture.directory.path) == true
        }
        XCTAssertTrue(confirmationShowsPath, app.debugDescription)
        app.buttons["取消"].click()
        XCTAssertTrue(noDirectories.exists)

        window.buttons[addID].click()
        XCTAssertTrue(enable.waitForExistence(timeout: 3))
        enable.click()
        let scope = window.staticTexts["index-settings-scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 10), window.debugDescription)
        XCTAssertTrue(scope.label == fixture.directory.path || scope.value as? String == fixture.directory.path)
        XCTAssertTrue(window.staticTexts["index-settings-progress"].waitForExistence(timeout: 6))
        captureWindow(window, named: "T196 授权目录及扫描进度")

        window.buttons["index-settings-remove"].click()
        let remove = app.buttons["移除目录"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "T196 移除索引确认")
        remove.click()
        XCTAssertTrue(noDirectories.waitForExistence(timeout: 8))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "index settings fixture")
    }
}
