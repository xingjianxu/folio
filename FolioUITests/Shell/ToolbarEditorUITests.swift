import XCTest

@MainActor
final class ToolbarEditorUITests: XCTestCase {
    private func edit(_ app: XCUIApplication) {
        app.windows.firstMatch.toolbars.descendants(matching: .any)["viewOptions"].firstMatch.click()
        app.menuItems["编辑工具栏…"].click()
        XCTAssertTrue(app.sheets.buttons["保存"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testReorderSaveRelaunchSortAndReset() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt"] { try Data().write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        let a = window.outlineRows.staticTexts["A.txt"]
        let b = window.outlineRows.staticTexts["B.txt"]
        XCTAssertTrue(a.waitForExistence(timeout: 8))
        edit(app)
        let sheet = app.sheets.firstMatch
        sheet.menuButtons["添加"].click()
        app.menuItems["命令按钮"].click()
        sheet.menuItems["反转名称排序"].click()
        let sort = sheet.outlineRows.staticTexts["反转名称排序"]
        let back = sheet.outlineRows.staticTexts["后退"]
        XCTAssertTrue(sort.waitForExistence(timeout: 4), sheet.debugDescription)
        sort.click()
        sort.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click(
            forDuration: 0.3, thenDragTo: back.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)),
            withVelocity: .slow, thenHoldForDuration: 0.4
        )
        expectation(for: NSPredicate { _, _ in sort.frame.midY < back.frame.midY }, evaluatedWith: app)
        waitForExpectations(timeout: 3)
        sort.click()
        let name = sheet.textFields["toolbar-title"]
        name.click()
        name.typeText("Sort")
        captureWindow(sheet, named: "T248 拖放重排并编辑名称")
        sheet.buttons["保存"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 4))
        let reverse = toolbar.buttons["reverseSortOrder"]
        XCTAssertTrue(window.workspaceSwitcher.isHittable, toolbar.debugDescription)
        resizeWindow(window, toWidth: 520)
        XCTAssertTrue(window.workspaceSwitcher.wait(for: \.isHittable, toEqual: true, timeout: 3), toolbar.debugDescription)
        resizeWindow(window, toWidth: 720)
        XCTAssertLessThan(reverse.frame.midX, toolbar.buttons["toggleSplitPane"].frame.midX)
        XCTAssertLessThan(reverse.frame.maxY, window.buttons["goBack"].frame.minY)
        XCTAssertFalse(toolbar.buttons["goBack"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(a.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertLessThan(reverse.frame.midX, toolbar.buttons["toggleSplitPane"].frame.midX)
        XCTAssertLessThan(reverse.frame.maxY, window.buttons["goBack"].frame.minY)
        XCTAssertFalse(toolbar.buttons["goBack"].exists)
        XCTAssertTrue(reverse.wait(for: \.isEnabled, toEqual: true, timeout: 5), toolbar.debugDescription)
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        captureWindow(window, named: "T248 重启后排序按钮在最前")
        reverse.click()
        expectation(for: NSPredicate { _, _ in b.frame.midY < a.frame.midY }, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        captureWindow(window, named: "T248 重启后工具栏逆序")
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["反转名称排序"].click()
        expectation(for: NSPredicate { _, _ in a.frame.midY < b.frame.midY }, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        edit(app)
        sheet.buttons["恢复默认"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 4))
        XCTAssertEqual(window.toolbars.count, 1)
        XCTAssertTrue(window.buttons["goBack"].exists)
        XCTAssertFalse(reverse.exists)
        captureWindow(window, named: "T248 恢复原生主工具栏")
    }

    func testGroupSharesCommandAvailabilityAndSelection() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["Notes.md"].waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }
        edit(app)
        let sheet = app.sheets.firstMatch
        let add = sheet.menuButtons["添加"]
        XCTAssertTrue(add.waitForExistence(timeout: 3), sheet.debugDescription)
        add.click()
        app.menuItems["分隔线"].click()
        add.click()
        app.menuItems["下拉分组"].click()
        let name = sheet.textFields["toolbar-title"]
        name.click()
        name.typeText("Select")
        captureWindow(sheet, named: "T248 分隔线与下拉分组")
        sheet.buttons["保存"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 4))
        let group = window.toolbars.descendants(matching: .any)["toolbar-group"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 4), window.debugDescription)
        captureWindow(window, named: "T248 已保存分组")
        group.click()
        let clear = window.toolbars.menuItems["toolbar-clearSelection"]
        XCTAssertFalse(clear.isEnabled)
        window.toolbars.menuItems["toolbar-selectAll"].click()
        group.click()
        XCTAssertTrue(clear.isEnabled)
        clear.click()
        app.menuBars.menuBarItems["浏览"].click()
        XCTAssertFalse(app.menuBars.menuItems["清除选择"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
    }
}
