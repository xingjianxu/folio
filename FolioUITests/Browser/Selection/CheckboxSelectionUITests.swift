import XCTest

final class CheckboxSelectionUITests: XCTestCase {
    @MainActor
    func testNarrowPaneActionsKeepPathEditingAndSelectionAvailable() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        XCTAssertTrue(window.buttons["toggleSplitPane"].waitForExistence(timeout: 5))
        resizeWindow(window, toWidth: 720)
        window.buttons["sidebar.cover"].click()
        window.buttons["toggleSplitPane"].click()
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 4))
        notes.click()
        let actions = window.descendants(matching: .any).matching(identifier: "paneActions")
        XCTAssertEqual(actions.count, 2)
        let editors = window.buttons.matching(identifier: "editPath").allElementsBoundByIndex
        XCTAssertEqual(editors.count, 2)
        XCTAssertTrue(editors.allSatisfy { $0.isHittable })
        let right = actions.allElementsBoundByIndex.max { $0.frame.midX < $1.frame.midX }
        XCTAssertTrue(right?.isHittable == true)
        right?.click()
        XCTAssertTrue(app.menuItems["临时展开"].exists)
        window.menuItems["选择模式"].hover()
        let checkbox = window.menuItems["复选框选择"]
        XCTAssertTrue(checkbox.waitForExistence(timeout: 4))
        checkbox.click()
        XCTAssertTrue(window.outlineRows.checkBoxes["checkItem.Notes.md"].waitForExistence(timeout: 4))
        XCTAssertFalse(window.outlineRows.checkBoxes["checkItem.封面草稿.pdf"].exists)
    }

    @MainActor
    func testPreviewThirdItemAndNavigateWithoutChangingChecks() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Other")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try Data().write(to: child.appending(path: "Inside.txt"))
        for name in ["A.txt", "B.txt", "C.txt"] {
            try Data("Preview of \(name)".utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let mode = window.buttons["checkboxSelection"]
        XCTAssertTrue(rows.staticTexts["C.txt"].waitForExistence(timeout: 8))
        mode.click()
        let a = rows.checkBoxes["checkItem.A.txt"]
        let b = rows.checkBoxes["checkItem.B.txt"]
        let c = rows.checkBoxes["checkItem.C.txt"]
        XCTAssertTrue(a.waitForExistence(timeout: 4), window.debugDescription)
        let disclosure = rows.descendants(matching: .any)["fileDisclosure.Other"].firstMatch
        let folderCheck = rows.checkBoxes["checkItem.Other"]
        XCTAssertTrue(disclosure.exists)
        XCTAssertLessThan(folderCheck.frame.maxX, disclosure.frame.minX)
        XCTAssertEqual(window.fileHeader("名称").frame.minX + 53, disclosure.frame.maxX + 6, accuracy: 1)
        a.click()
        b.click()
        rows.staticTexts["C.txt"].click()
        let summary = window.staticTexts["browserSummary"]
        func verifyChecks() {
            XCTAssertEqual(a.value as? Int, 1)
            XCTAssertEqual(b.value as? Int, 1)
            XCTAssertEqual(c.value as? Int, 0)
            XCTAssertTrue((summary.value as? String)?.contains(" · 已选 2 项目") == true, window.debugDescription)
        }
        verifyChecks()
        captureWindow(window, named: "T121 勾选两项，焦点在第三项")
        app.typeKey(.space, modifierFlags: [])
        let panel = app.windows["Quick Look"]
        XCTAssertTrue(panel.staticTexts["C.txt"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(panel, named: "T121 预览未勾选的第三项")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        verifyChecks()
        rows.staticTexts["Other"].doubleClick()
        XCTAssertTrue(rows.staticTexts["Inside.txt"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(rows.checkBoxes.firstMatch.value as? Int, 0)
        window.buttons["goBack"].click()
        XCTAssertTrue(c.waitForExistence(timeout: 5))
        verifyChecks()
        try FileManager.default.removeItem(at: fixture.directory.appending(path: "A.txt"))
        XCTAssertTrue(a.waitForNonExistence(timeout: 7))
        XCTAssertEqual(b.value as? Int, 1)
        XCTAssertTrue((summary.value as? String)?.contains(" · 已选 1 项目") == true)
        captureWindow(window, named: "T121 返回后目录移除一项")
        mode.click()
        XCTAssertTrue(b.waitForNonExistence(timeout: 4))
        XCTAssertTrue(rows.containing(.staticText, identifier: "B.txt").firstMatch.isSelected)
        rows.staticTexts["C.txt"].click()
        XCTAssertFalse(rows.containing(.staticText, identifier: "B.txt").firstMatch.isSelected)
        XCTAssertTrue(rows.containing(.staticText, identifier: "C.txt").firstMatch.isSelected)
        captureWindow(window, named: "T121 恢复标准选择")
    }

    @MainActor
    func testModeIsLocalToThePaneAndSelectAllChecksEveryRow() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let toggle = window.buttons["checkboxSelection"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        toggle.click()
        let rows = window.outlineRows
        let notes = rows.checkBoxes["checkItem.Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 4))
        notes.click()
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(rows.containing(.staticText, identifier: "Photo 2.jpg").firstMatch.isSelected)
        XCTAssertEqual(notes.value as? Int, 1)
        app.typeKey("a", modifierFlags: .command)
        let summary = window.staticTexts["browserSummary"]
        XCTAssertTrue((summary.value as? String)?.contains(" · 已选 4 项目") == true, window.debugDescription)
        window.toolbars.buttons["toggleSplitPane"].click()
        let reports = rows.staticTexts.matching(identifier: "Report.pdf")
        let second = reports.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 4))
        second.click()
        XCTAssertEqual(rows.checkBoxes.count, 4)
        XCTAssertTrue((summary.value as? String)?.contains(" · 已选 1 项目") == true)
        XCTAssertEqual(notes.value as? Int, 1)
        captureWindow(window, named: "T121 左侧全选，右侧标准选择")
    }
}
