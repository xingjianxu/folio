import XCTest

@MainActor
final class ExtraToolbarUITests: XCTestCase {
    private func edit(_ app: XCUIApplication, placement: String, rows: Int, activity: Bool = false,
                      always: Bool = false, longTitle: Bool = false) {
        app.windows.firstMatch.toolbars.descendants(matching: .any)["viewOptions"].firstMatch.click()
        app.menuItems["编辑工具栏…"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.buttons["保存"].waitForExistence(timeout: 5))
        if activity { sheet.checkBoxes["显示活动栏"].click() }
        sheet.descendants(matching: .any)["附加工具栏"].firstMatch.click()
        let position = sheet.popUpButtons["extraPlacement"]
        XCTAssertTrue(position.waitForExistence(timeout: 3), sheet.debugDescription)
        position.click()
        position.menuItems[placement].click()
        let lines = sheet.popUpButtons["extraRows"]
        if lines.value as? String != String(rows) {
            lines.click()
            lines.menuItems[String(rows)].click()
        }
        if always {
            let condition = sheet.popUpButtons["extraSelection"]
            condition.click()
            condition.menuItems["始终显示"].click()
        }
        if longTitle {
            sheet.outlineRows.staticTexts["反选"].click()
            let title = sheet.textFields["toolbar-title"]
            title.click()
            title.typeText("Invert selection in this pane")
        }
        captureWindow(sheet, named: "T249 工具栏配置 · \(placement)")
        sheet.buttons["保存"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 4))
    }

    func testMultiSelectionAndIndependentSpaces() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt"] { try Data().write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let a = window.outlineRows.staticTexts["A.txt"]
        let b = window.outlineRows.staticTexts["B.txt"]
        let clear = window.buttons["extra-toolbar-clearSelection"]
        let copy = window.buttons["extra-toolbar-copy"]
        let activity = window.buttons["activity-toggleInspector"]
        XCTAssertTrue(a.waitForExistence(timeout: 8))
        a.click()
        XCUIElement.perform(withKeyModifiers: .command) { b.click() }
        XCTAssertFalse(clear.exists)
        XCTAssertFalse(activity.exists)
        captureWindow(window, named: "T249 默认仅原生工具栏")
        edit(app, placement: "顶部", rows: 2, activity: true)
        XCTAssertTrue(clear.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertTrue(activity.exists)
        XCTAssertLessThan(clear.frame.midY, copy.frame.midY)
        XCTAssertTrue(copy.isEnabled)
        captureWindow(window, named: "T249 多选出现两行操作")
        copy.click()
        let confirm = app.buttons["confirmTransfer"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        XCTAssertFalse(confirm.isEnabled)
        captureWindow(app.sheets.firstMatch, named: "T249 单栏复制需选目标")
        app.sheets.buttons["取消"].click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 3))
        clear.click()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3))
        a.click()
        XCTAssertFalse(clear.exists)
        XCUIElement.perform(withKeyModifiers: .command) { b.click() }
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        createSpace("Studio", in: app)
        XCTAssertTrue(a.waitForExistence(timeout: 8))
        a.click()
        XCUIElement.perform(withKeyModifiers: .command) { b.click() }
        XCTAssertFalse(clear.exists)
        XCTAssertFalse(activity.exists)
        captureWindow(window, named: "T249 新空间多选不继承原工具栏")
        let menu = window.descendants(matching: .any)["sidebarWorkspace"]
        menu.click()
        menu.menuItems["默认空间"].click()
        XCTAssertTrue(activity.waitForExistence(timeout: 5))
        XCTAssertFalse(window.buttons["activity-commandSearch"].exists)
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(app.textFields["commandQuery"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
    }

    func testSideDocksKeepPaneSelection() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        edit(app, placement: "左侧", rows: 1, always: true)
        let clear = window.buttons["extra-toolbar-clearSelection"]
        XCTAssertTrue(clear.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(clear.isEnabled)
        XCTAssertLessThan(clear.frame.midX, notes.frame.minX)
        captureWindow(window, named: "T249 左侧停靠")
        edit(app, placement: "右侧", rows: 1)
        XCTAssertTrue(clear.isEnabled)
        XCTAssertGreaterThan(clear.frame.midX, notes.frame.midX)
        captureWindow(window, named: "T249 右侧停靠")
        clear.click()
        XCTAssertFalse(clear.isEnabled)
    }

    func testFloatingAndOverflowKeepCommandsReachable() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        edit(app, placement: "浮动", rows: 2, always: true)
        let handle = window.descendants(matching: .any)["extra-handle"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 3), window.debugDescription)
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let y = handle.frame.midY
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 25, dy: -80)))
        XCTAssertLessThan(handle.frame.midY, y - 30)
        captureWindow(window, named: "T249 拖动浮动工具栏")
        edit(app, placement: "底部", rows: 1, longTitle: true)
        resizeWindow(window, toWidth: 520)
        defer { resizeWindow(window, toWidth: 720) }
        let overflow = window.descendants(matching: .any)["extra-overflow"].firstMatch
        XCTAssertTrue(overflow.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertFalse(handle.exists)
        notes.click()
        captureWindow(window, named: "T249 窄窗收起工具栏")
        overflow.click()
        let clear = app.menuItems["extra-toolbar-clearSelection"]
        XCTAssertTrue(clear.isEnabled)
        clear.click()
        overflow.click()
        XCTAssertFalse(clear.isEnabled)
        app.typeKey(.escape, modifierFlags: [])
    }
}
