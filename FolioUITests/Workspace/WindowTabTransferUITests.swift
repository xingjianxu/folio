import XCTest

@MainActor
final class WindowTabTransferUITests: XCTestCase {
    private func openSecondWindow(_ app: XCUIApplication) {
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.windows.element(boundBy: 1).waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
    }

    private func drag(_ tab: XCUIElement, to target: XCUIElement) {
        let center = CGVector(dx: 0.5, dy: 0.5)
        tab.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.3, thenDragTo: target.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
    }

    private func tabs(_ window: XCUIElement, _ prefix: String) -> XCUIElementQuery {
        window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND NOT identifier BEGINSWITH %@", "\(prefix).", "\(prefix).close."
        ))
    }

    func testMoveLocationIntoInactivePaneAndRouteMenuToDestination() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let front = app.windows.firstMatch
        XCTAssertTrue(front.buttons["toggleSplitPane"].waitForExistence(timeout: 5))
        front.buttons["toggleSplitPane"].click()
        front.buttons["sidebar.cover"].click()
        let destination = app.windows.containing(.staticText, identifier: "封面草稿.pdf").firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 3))
        openSecondWindow(app)
        front.buttons["newLocationTab"].click()
        front.buttons["sidebar.album"].click()
        reverseNameSort(in: app)
        let photo = "旅行照片.jpg"
        let project = "Project.pdf"
        front.outlineRows.staticTexts[photo].click()
        let photoFirst = front.staticTexts[photo].frame.midY < front.staticTexts[project].frame.midY
        let id = tabs(front, "locationTab").element(boundBy: 1).identifier
        let tab = front.buttons[id]
        captureWindow(front, named: "T078 拖动前画册反序并选中照片")
        drag(tab, to: destination.buttons["editPath"])
        XCTAssertTrue(tab.exists)
        XCTAssertFalse(destination.buttons[id].exists)
        drag(tab, to: destination.buttons.matching(identifier: "newLocationTab").element(boundBy: 0))
        XCTAssertTrue(destination.buttons[id].waitForExistence(timeout: 4), "移动的标签页应出现在目标窗口")
        XCTAssertEqual(destination.buttons[id].value as? String, "已选中")
        XCTAssertTrue(destination.buttons["breadcrumb.album"].exists)
        XCTAssertEqual(destination.staticTexts[photo].frame.midY < destination.staticTexts[project].frame.midY, photoFirst)
        XCTAssertTrue(destination.outlineRows.containing(.staticText, identifier: photo).firstMatch.isSelected)
        let source = app.windows.containing(.staticText, identifier: "Report.pdf").firstMatch
        XCTAssertTrue(source.buttons["breadcrumb.root"].exists)
        XCTAssertEqual(tabs(source, "locationTab").count, 1)
        XCTAssertEqual(app.windows.count, 2)
        captureWindow(destination, named: "T078 接收画册后激活左栏并保留反序与选区")
        captureWindow(source, named: "T078 原窗口选中相邻标签并保留位置栏")
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["反转名称排序"].click()
        XCTAssertNotEqual(destination.staticTexts[photo].frame.midY < destination.staticTexts[project].frame.midY, photoFirst)
        XCTAssertLessThan(source.staticTexts["Notes.md"].frame.midY, source.staticTexts["Report.pdf"].frame.midY)
    }
}

extension WindowTabTransferUITests {
    func testExchangeWorkspaceLayoutsBetweenTwoWindows() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes", "--test-workspaces"])
        let front = app.windows.firstMatch
        XCTAssertTrue(front.buttons["toggleSplitPane"].waitForExistence(timeout: 6))
        front.buttons["toggleSplitPane"].click()
        front.buttons["sidebar.pages"].click()
        XCTAssertTrue(front.staticTexts["内页草稿.pdf"].waitForExistence(timeout: 4))
        openSecondWindow(app)
        let windows = app.windows.allElementsBoundByIndex
        XCTAssertEqual(windows.count, 2)
        let source = windows[0]
        let destination = windows[1]
        XCTAssertTrue(source.buttons["sidebar.cover"].waitForExistence(timeout: 4))
        source.buttons["sidebar.cover"].click()
        XCTAssertTrue(source.staticTexts["封面草稿.pdf"].waitForExistence(timeout: 4))
        source.workspaceSwitcher.click()
        app.menuItems["在其他窗口打开当前布局"].firstMatch.hover()
        app.menuItems.matching(NSPredicate(format: "title BEGINSWITH '交换布局'")).firstMatch.click()
        XCTAssertTrue(source.staticTexts["内页草稿.pdf"].waitForExistence(timeout: 5), "原窗口应接收完整双栏布局")
        XCTAssertTrue(source.staticTexts["Report.pdf"].exists)
        XCTAssertTrue(destination.staticTexts["封面草稿.pdf"].waitForExistence(timeout: 5), "目标窗口应接收单栏布局")
        XCTAssertFalse(destination.staticTexts["内页草稿.pdf"].exists)
    }
}
