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
        drag(tab, to: destination.buttons["newTaskTab"])
        XCTAssertTrue(tab.exists)
        XCTAssertFalse(destination.buttons[id].exists)
        drag(tab, to: destination.buttons.matching(identifier: "newLocationTab").element(boundBy: 0))
        XCTAssertTrue(destination.buttons[id].waitForExistence(timeout: 4))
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

    func testMoveSplitTaskAndIgnoreInvalidDropInSingleWindow() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let front = app.windows.firstMatch
        XCTAssertTrue(front.buttons["newTaskTab"].waitForExistence(timeout: 5))
        front.buttons["newTaskTab"].click()
        expandTaskTabs(in: front)
        front.buttons["toggleSplitPane"].click()
        front.buttons["sidebar.pages"].click()
        let id = tabs(front, "taskTab").element(boundBy: 1).identifier
        let source = app.windows[front.identifier]
        drag(front.buttons[id], to: front.staticTexts["内页草稿.pdf"])
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(app.windows.count, 1)
        XCTAssertEqual(tabs(front, "taskTab").element(boundBy: 1).identifier, id)
        XCTAssertEqual(front.buttons[id].value as? String, "已选中")
        captureWindow(front, named: "T078 单窗口无效落点后保留双栏任务")

        openSecondWindow(app)
        front.buttons["newTaskTab"].click()
        expandTaskTabs(in: front)
        let target = tabs(front, "taskTab").element(boundBy: 0)
        let targetID = target.identifier
        let destination = app.windows.containing(.button, identifier: targetID).firstMatch
        drag(source.buttons[id], to: target)
        XCTAssertTrue(destination.buttons[id].waitForExistence(timeout: 4))
        XCTAssertEqual(tabs(destination, "taskTab").element(boundBy: 0).identifier, id)
        XCTAssertEqual(destination.buttons[id].value as? String, "已选中")
        XCTAssertTrue(destination.staticTexts["内页草稿.pdf"].exists)
        XCTAssertTrue(destination.staticTexts["Report.pdf"].exists)
        XCTAssertEqual(app.windows.count, 2)
        captureWindow(destination, named: "T078 移入任务保留双栏")

        XCTAssertEqual(tabs(source, "taskTab").count, 0)
        drag(destination.buttons[id], to: source.buttons["newTaskTab"])
        XCTAssertTrue(source.buttons[id].waitForExistence(timeout: 4))
        XCTAssertEqual(source.buttons[id].value as? String, "已选中")
        XCTAssertFalse(destination.buttons[id].exists)
        XCTAssertTrue(source.staticTexts["内页草稿.pdf"].exists)
        captureWindow(source, named: "T078 拖回单标签窗口的工具栏新增按钮")
    }
}
