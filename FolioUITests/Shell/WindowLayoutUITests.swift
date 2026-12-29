import XCTest

final class WindowLayoutUITests: XCTestCase {
    @MainActor
    func testResizeKeepsBothPathsAndSelections() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        defer { resizeWindow(window, toWidth: 720) }
        let fields = window.descendants(matching: .any)
        let cover = window.outlineRows.staticTexts["封面草稿.pdf"]
        let report = window.outlineRows.staticTexts["Report.pdf"]
        let inspector = fields["inspectorName"]
        let sidebar = window.buttons["sidebar.cover"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        sidebar.click()
        cover.click()
        window.buttons["toggleSplitPane"].click()
        report.click()
        // A previous two-window test may leave this window against the right edge.
        // Anchor the active window on the left before expanding its frame.
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        resizeWindow(window, toWidth: 900)
        window.buttons["toggleInspector"].click()
        XCTAssertTrue(inspector.waitForExistence(timeout: 3))
        XCTAssertEqual(inspector.label, "名称，Report.pdf")
        captureWindow(window, named: "T027 双栏及检查器")

        resizeWindow(window, toWidth: 720)
        XCTAssertEqual(window.frame.height, 480, accuracy: 2)
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 3))
        XCTAssertTrue(sidebar.exists)
        XCTAssertTrue(fields["paneDivider"].exists)
        XCTAssertEqual(fields["paneTarget"].value as? String, "/设计项目/画册/封面（只读）")
        XCTAssertEqual(window.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count, 2)
        captureWindow(window, named: "T027 自动收起检查器")

        resizeWindow(window, toWidth: 640)
        let floatingSidebar = window.buttons["floatingSidebar"]
        XCTAssertTrue(floatingSidebar.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(fields["paneDivider"].exists)
        XCTAssertFalse(inspector.exists, window.debugDescription)
        floatingSidebar.click()
        XCTAssertTrue(app.buttons["sidebar.cover"].waitForExistence(timeout: 3), app.debugDescription)
        captureWindow(window, named: "T027 浮动侧边栏")
        app.typeKey(.escape, modifierFlags: [])

        resizeWindow(window, toWidth: 520)
        let target = window.buttons["focusedPaneTarget"]
        XCTAssertTrue(target.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(target.label.contains("/设计项目/画册/封面"))
        XCTAssertTrue(report.exists)
        XCTAssertFalse(cover.exists)
        captureWindow(window, named: "T027 聚焦右栏")
        target.click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertEqual(window.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count, 1)

        resizeWindow(window, toWidth: 900)
        XCTAssertTrue(inspector.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertEqual(inspector.label, "名称，封面草稿.pdf")
        XCTAssertTrue(sidebar.exists)
        XCTAssertTrue(report.exists)
        XCTAssertTrue(cover.exists)
        XCTAssertEqual(window.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count, 2)
        XCTAssertEqual(fields["paneTarget"].value as? String, "/示例文件")
        XCTAssertFalse(window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'taskTab.'")).firstMatch.exists)
        captureWindow(window, named: "T027 恢复双栏及检查器")
    }

    @MainActor
    func testManuallyClosedRegionsStayClosed() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        defer { resizeWindow(window, toWidth: 720) }
        let title = window.staticTexts["windowInspectorTitle"]
        let toggle = window.buttons["toggleInspector"]
        let notes = window.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        toggle.click()
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        toggle.click()
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
        let initial = notes.frame.minX
        let buttons = window.toolbars.buttons.allElementsBoundByIndex
        buttons.min { $0.frame.minX < $1.frame.minX }?.click()
        expectation(for: NSPredicate { _, _ in notes.frame.minX < initial - 100 }, evaluatedWith: window)
        waitForExpectations(timeout: 3)
        resizeWindow(window, toWidth: 640)
        resizeWindow(window, toWidth: 900)
        XCTAssertFalse(title.exists)
        XCTAssertLessThan(notes.frame.minX, initial - 100)
        captureWindow(window, named: "T027 保留手动关闭偏好")
    }
}
