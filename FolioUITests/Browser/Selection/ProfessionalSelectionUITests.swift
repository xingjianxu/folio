import XCTest

@MainActor
final class ProfessionalSelectionUITests: XCTestCase {
    func testFocusSpacePreviewAndContinuousSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt", "C.txt", "D.txt"] {
            try Data("Contents of \(name)".utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let summary = window.staticTexts["browserSummary"]
        let panel = app.windows["Quick Look"]
        func count(_ n: Int) {
            XCTAssertTrue((summary.value as? String)?.hasPrefix("共 4 项 · 已选 \(n) 项目") == true, window.debugDescription)
        }
        func mark(_ file: String) -> XCUIElement {
            rows.images["selectionMark." + file]
        }
        XCTAssertTrue(rows.staticTexts["A.txt"].waitForExistence(timeout: 8))
        // Quick Look can change access times. Keep the drag endpoints in name order.
        let names = window.fileHeader("名称")
        names.click()
        XCTAssertEqual(names.value as? String, "升序")
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems.matching(identifier: "选择模式").firstMatch.hover()
        app.menuBars.menuItems["专业选择"].click()
        XCTAssertTrue(mark("A.txt").waitForExistence(timeout: 3), window.debugDescription)
        rows.staticTexts["A.txt"].click()
        app.typeKey(.space, modifierFlags: [])
        count(1)
        XCTAssertFalse(panel.exists)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(rows.containing(.staticText, identifier: "B.txt").firstMatch.isSelected)
        count(1)
        mark("D.txt").click()
        count(1)
        rows.staticTexts["C.txt"].click()
        count(1)
        XCTAssertEqual(mark("A.txt").label, "已选 A.txt")
        captureWindow(window, named: "T122 已选 A，焦点移到 C")
        app.typeKey(.space, modifierFlags: .shift)
        XCTAssertTrue(panel.staticTexts["C.txt"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(panel, named: "T122 ⇧空格预览未选中的 C")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        count(1)

        let middle = CGVector(dx: 0.5, dy: 0.5)
        let b = mark("B.txt").coordinate(withNormalizedOffset: middle)
        let d = mark("D.txt").coordinate(withNormalizedOffset: middle)
        b.click(forDuration: 0.2, thenDragTo: d)
        count(4)
        captureWindow(window, named: "T122 从 B 向下划选到 D")
        d.click(forDuration: 0.2, thenDragTo: b)
        count(1)
        XCTAssertEqual(mark("A.txt").label, "已选 A.txt")
        captureWindow(window, named: "T122 从 D 向上取消到 B")
        app.typeKey("l", modifierFlags: .command)
        let path = window.textFields["pathEditor"]
        XCTAssertTrue(path.waitForExistence(timeout: 3))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Design Drafts")
        XCTAssertEqual(path.value as? String, "Design Drafts")
        count(1)
        XCTAssertFalse(panel.exists)
        captureWindow(window, named: "T122 路径输入保留空格")
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["checkboxSelection"].click()
        XCTAssertTrue(mark("A.txt").waitForNonExistence(timeout: 3))
        rows.staticTexts["D.txt"].click()
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(panel.staticTexts["D.txt"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(panel, named: "T122 标准选择空格预览 D")
    }

    func testSpaceDefaultAndPaneOverride() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "A.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["A.txt"].waitForExistence(timeout: 8))
        createSpace("Studio", in: app)
        let menu = window.workspaceSwitcher
        menu.click()
        menu.menuItems["编辑当前空间…"].click()
        let picker = app.popUpButtons["spaceSelectionMode"]
        XCTAssertTrue(picker.waitForExistence(timeout: 4))
        picker.click()
        picker.menuItems["专业选择"].click()
        captureWindow(window, named: "T122 空间默认选择模式")
        app.buttons["saveSpace"].click()
        let marks = window.outlineRows.images.matching(identifier: "selectionMark.A.txt")
        XCTAssertTrue(marks.firstMatch.waitForExistence(timeout: 4))
        window.buttons["checkboxSelection"].click()
        XCTAssertTrue(marks.firstMatch.waitForNonExistence(timeout: 3))
        window.toolbars.buttons["toggleSplitPane"].click()
        XCTAssertTrue(marks.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(marks.count, 1)
        captureWindow(window, named: "T122 左栏覆盖为标准，右栏跟随空间")
        menu.click()
        menu.menuItems["默认空间"].click()
        XCTAssertTrue(marks.firstMatch.waitForNonExistence(timeout: 5))
        menu.click()
        menu.menuItems["Studio"].click()
        XCTAssertTrue(marks.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(marks.count, 1)
        captureWindow(window, named: "T122 切回空间恢复两种选择模式")
    }
}
