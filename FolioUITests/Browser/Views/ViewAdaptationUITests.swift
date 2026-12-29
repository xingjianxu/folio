import XCTest

@MainActor
final class ViewAdaptationUITests: XCTestCase {
    func testGlobalTemplateAndDirectoryOptOutPreserveManualOrder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["A.JPG", "B.png"] {
            try Data(name.utf8).write(to: folder.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let photos = window.outlineRows.staticTexts["Photos"]
        let first = window.outlineRows.staticTexts["A.JPG"]
        let last = window.outlineRows.staticTexts["B.png"]
        let kind = window.outlineRows.staticTexts["JPG"]
        let size = window.staticTexts["大小"]
        let done = app.buttons["finishViewAdaptation"]
        func editSettings() {
            let menu = window.menuButtons["browserViewMenu"]
            XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            menu.click()
            app.menuItems["自动适配视图…"].click()
            XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(photos.waitForExistence(timeout: 8))
        photos.doubleClick()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(kind.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(size.waitForExistence(timeout: 3), window.debugDescription)
        reverseNameSort(in: app)
        expectation(for: NSPredicate { _, _ in first.frame.midY > last.frame.midY }, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        editSettings()
        app.descendants(matching: .any)["adaptViewsGlobally"].firstMatch.click()
        app.popUpButtons["adaptTemplate.images"].click()
        app.menuItems["文档列表"].click()
        let settings = XCTAttachment(screenshot: app.screenshot())
        settings.name = "T204 图片目录使用指定的文档列表"
        settings.lifetime = .keepAlways
        add(settings)
        done.click()
        XCTAssertTrue(kind.waitForNonExistence(timeout: 4))
        XCTAssertFalse(size.exists)
        XCTAssertGreaterThan(first.frame.midY, last.frame.midY)
        captureWindow(window, named: "T204 指定模板保留手动逆序")
        editSettings()
        app.popUpButtons["adaptCurrentDirectory"].click()
        app.menuItems["关闭"].click()
        done.click()
        XCTAssertTrue(kind.waitForExistence(timeout: 4))
        window.buttons["goBack"].click()
        XCTAssertTrue(photos.waitForExistence(timeout: 5))
        photos.doubleClick()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(kind.exists && size.exists)
        XCTAssertGreaterThan(first.frame.midY, last.frame.midY)
        captureWindow(window, named: "T204 当前目录关闭后重访保持普通列表")
        for name in ["A.JPG", "B.png"] {
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: name)), Data(name.utf8))
        }
    }
}
