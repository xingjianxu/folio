import XCTest

@MainActor
final class BrowserTreemapUITests: XCTestCase {
    private func choose(_ app: XCUIApplication, _ menu: String, _ command: String) {
        let button = app.menuButtons[menu]
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 5), app.debugDescription)
        button.click()
        let item = app.menuItems[command]
        XCTAssertTrue(item.exists || item.waitForExistence(timeout: 3), app.debugDescription)
        item.click()
    }

    func testLiveSizesNavigationAndListSummary() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Album")
        let nested = child.appending(path: "Pages")
        let empty = fixture.directory.appending(path: "Empty")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        try Data(repeating: 5, count: 6000).write(to: nested.appending(path: "Page.txt"))
        try Data(repeating: 6, count: 2000).write(to: child.appending(path: "Cover.txt"))
        try Data(repeating: 7, count: 2000).write(to: fixture.directory.appending(path: "Notes.txt"))
        try Data().write(to: fixture.directory.appending(path: "Zero"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let buttons = window.buttons
        let summary = window.staticTexts["treemapSummary"]
        let status = window.staticTexts["browserSummary"]
        func check(_ element: XCUIElement, _ text: String) {
            if element.exists, (element.value as? String)?.contains(text) == true { return }
            let condition = NSPredicate(format: "value CONTAINS %@", text)
            let match = XCTNSPredicateExpectation(predicate: condition, object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 6), .completed, window.debugDescription)
        }
        func bytes(_ value: Int64) -> String { value.formatted(.byteCount(style: .file)) }

        XCTAssertTrue(window.outlineRows.staticTexts["Album"].waitForExistence(timeout: 10))
        resizeWindow(window, toWidth: 720)
        choose(app, "directorySizeOptions", "仅手动计算")
        choose(app, "browserViewMenu", "空间占用树状图")
        check(summary, "另有 2 项大小未知")
        XCTAssertFalse(buttons["treemapTile.Album"].exists)
        XCTAssertFalse(buttons["treemapTile.Zero"].exists)
        check(window.menuButtons["directorySize.Album"], "未计算")
        captureWindow(window, named: "T218 未计算目录、零字节与已知大小")
        choose(app, "directorySize.Empty", "计算目录大小")
        check(window.menuButtons["directorySize.Empty"], "空目录")
        XCTAssertFalse(buttons["treemapTile.Empty"].exists)
        choose(app, "directorySize.Album", "计算目录大小")
        check(summary, bytes(10000))
        let album = buttons["treemapTile.Album"]
        let notes = buttons["treemapTile.Notes.txt"]
        XCTAssertTrue(album.waitForExistence(timeout: 4))
        let ratio = album.frame.width * album.frame.height / (notes.frame.width * notes.frame.height)
        XCTAssertEqual(ratio, 4, accuracy: 0.2)
        captureWindow(window, named: "T218 文件和目录按 1 比 4 分配面积")
        album.click()
        check(window.menuButtons["directorySize.Pages"], "未计算")
        choose(app, "directorySize.Pages", "计算目录大小")
        check(summary, bytes(8000))
        check(status, bytes(8000))
        captureWindow(window, named: "T218 子目录逻辑大小与底栏一致")
        buttons["treemapList"].click()
        XCTAssertTrue(window.outlineRows.staticTexts["Pages"].waitForExistence(timeout: 4))
        check(status, bytes(8000))
        captureWindow(window, named: "T218 同一子目录的列表")
        choose(app, "browserViewMenu", "空间占用树状图")
        buttons["treemapEnter.Pages"].click()
        check(summary, bytes(6000))
        buttons["treemapTile.Page.txt"].click()
        buttons["treemapList"].click()
        let page = window.outlineRows.containing(.staticText, identifier: "Page.txt").firstMatch
        XCTAssertTrue(page.wait(for: \.isSelected, toEqual: true, timeout: 5))
        window.buttons["goBack"].click()
        XCTAssertTrue(window.outlineRows.staticTexts["Pages"].waitForExistence(timeout: 5))
        window.buttons["goBack"].click()
        XCTAssertTrue(window.outlineRows.staticTexts["Album"].waitForExistence(timeout: 5))
        choose(app, "browserViewMenu", "空间占用树状图")
        buttons["treemapEnter.Empty"].click()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(buttons["treemapTile.Album"].exists)
        captureWindow(window, named: "T218 进入空目录")
    }

    func testSearchUsesOnlyMatchingFilesAndLocatesOriginal() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Sun.txt", "Rain.txt"] {
            try Data(repeating: 1, count: 3000).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let row = app.windows.firstMatch.outlineRows.containing(.staticText, identifier: "Sun.txt").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Sun")
        app.checkBoxes["fullSearchTraverse"].click()
        XCTAssertTrue(app.buttons["fullSearchResult.Sun.txt"].waitForExistence(timeout: 8))
        choose(app, "searchViewMenu", "空间占用树状图")
        let tile = app.buttons["treemapTile.Sun.txt"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["treemapTile.Rain.txt"].exists)
        captureWindow(app.windows.firstMatch, named: "T218 搜索仅统计命中")
        tile.click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }
}
