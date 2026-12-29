import XCTest

final class SelectionInspectorUITests: XCTestCase {
    @MainActor
    func testLiveInspectorShowsPDFThumbnailOnlyForSingleSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data("Sample note".utf8).write(to: fixture.directory.appending(path: "Note.txt"))
        var page = CGRect(x: 0, y: 0, width: 160, height: 210)
        let url = fixture.directory.appending(path: "Cover.pdf")
        let pdf = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &page, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(red: 0.2, green: 0.3, blue: 0.8, alpha: 1)
        pdf.fill(page.insetBy(dx: 5, dy: 5))
        pdf.endPDFPage()
        pdf.closePDF()
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows["Fixture"]
        let cover = window.outlineRows.staticTexts["Cover.pdf"]
        XCTAssertTrue(cover.waitForExistence(timeout: 8))
        cover.click()
        window.buttons["toggleInspector"].click()
        let image = window.images["inspectorPreviewImage"]
        XCTAssertTrue(image.waitForExistence(timeout: 8), window.debugDescription)
        let inspector = window.scrollViews["selectionInspectorScroll"]
        XCTAssertLessThanOrEqual(image.frame.width, inspector.frame.width)
        XCTAssertGreaterThan(image.frame.height, image.frame.width)
        XCUIElement.perform(withKeyModifiers: .command) { window.outlineRows.staticTexts["Note.txt"].click() }
        XCTAssertTrue(image.waitForNonExistence(timeout: 3))
        XCTAssertFalse(window.buttons["inspectorQuickLook"].exists)
    }

    @MainActor
    func testInspectorQuickLookUsesSelectedFileAndReturnsFocus() {
        continueAfterFailure = false
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        window.buttons["toggleInspector"].click()
        XCTAssertTrue(window.staticTexts["inspectorPreviewText"].waitForExistence(timeout: 4))
        window.buttons["inspectorQuickLook"].click()
        let title = app.staticTexts["previewTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Notes.md")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 4))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(window.descendants(matching: .any)["previewLandscape"].waitForExistence(timeout: 4))
        XCTAssertFalse(window.staticTexts["inspectorPreviewText"].exists)
        window.buttons["closeInspector"].click()
        XCTAssertTrue(window.staticTexts["windowInspectorTitle"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Photo 2.jpg").firstMatch.isSelected)
    }

    @MainActor
    func testLiveInspectorExcerptTracksSelectionAndOpensSystemQuickLook() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = ["First.txt", "Second.txt"]
        for name in files {
            try Data("Excerpt of \(name)".utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows["Fixture"]
        let first = window.outlineRows.staticTexts[files[0]]
        let second = window.outlineRows.staticTexts[files[1]]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        window.buttons["toggleInspector"].click()
        let excerpt = window.staticTexts["inspectorPreviewText"]
        XCTAssertTrue(excerpt.waitForExistence(timeout: 5))
        XCTAssertEqual(excerpt.value as? String, "Excerpt of First.txt")
        second.click()
        expectation(for: NSPredicate(format: "value == %@", "Excerpt of Second.txt"), evaluatedWith: excerpt)
        waitForExpectations(timeout: 5)
        window.buttons["inspectorQuickLook"].click()
        let panel = app.windows["Quick Look"]
        XCTAssertTrue(panel.staticTexts[files[1]].waitForExistence(timeout: 5), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: files[1]).firstMatch.isSelected)
    }

    @MainActor
    func testChangingClearingAndRestoringSelection() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let toggle = window.buttons["toggleInspector"]
        let fields = window.descendants(matching: .any)
        let name = fields["inspectorName"]
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let report = window.outlineRows.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        toggle.click()
        XCTAssertTrue(name.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertEqual(name.label, "名称，Notes.md", window.debugDescription)
        XCTAssertEqual(fields["inspectorType"].label, "类型，MD")
        XCTAssertEqual(window.staticTexts.matching(identifier: "Notes.md").count, 1)
        report.click()
        XCTAssertEqual(name.label, "名称，Report.pdf")
        XCTAssertEqual(fields["inspectorType"].label, "类型，PDF")
        captureWindow(window, named: "T024 换选文件")

        XCUIElement.perform(withKeyModifiers: .command) { notes.click() }
        XCTAssertEqual(name.label, "选区，已选 2 项")
        XCTAssertFalse(window.buttons["inspectorQuickLook"].exists)
        XCTAssertFalse(window.staticTexts["inspectorPreviewText"].exists)
        XCTAssertEqual(fields["inspectorType"].label, "类型，多种类型")
        XCTAssertEqual(fields["inspectorModified"].label, "修改时间，多个值")
        toggle.click()
        XCTAssertTrue(name.waitForNonExistence(timeout: 3))
        XCTAssertEqual(window.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count, 2)
        toggle.click()
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        XCTAssertEqual(name.label, "选区，已选 2 项")
        captureWindow(window, named: "T024 重新打开检查器保留多选")

        XCUIElement.perform(withKeyModifiers: .command) {
            notes.click()
            report.click()
        }
        XCTAssertTrue(window.staticTexts["inspectorEmpty"].waitForExistence(timeout: 3))
        XCTAssertFalse(name.exists)
        XCTAssertFalse(fields["inspectorModified"].exists)
        captureWindow(window, named: "T024 清空选区")
    }

    @MainActor
    func testSwitchingPanesFollowsTheSourceAndKeepsTheTarget() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let split = window.buttons["toggleSplitPane"]
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        window.buttons["sidebar.cover"].click()
        window.outlineRows.staticTexts["封面草稿.pdf"].click()
        split.click()
        window.outlineRows.staticTexts["Report.pdf"].click()
        window.buttons["toggleInspector"].click()
        let fields = window.descendants(matching: .any)
        let source = fields["inspectorSource"]
        XCTAssertTrue(source.waitForExistence(timeout: 3))
        XCTAssertEqual(source.label, "来源，/示例文件")
        window.staticTexts["windowInspectorTitle"].click()
        let direction = fields["paneDirection"]
        direction.click()
        XCTAssertTrue(app.menuItems["目标  /设计项目/画册/封面（只读）"].waitForExistence(timeout: 5), app.debugDescription)
        app.menuItems["交换源和目标"].click()
        XCTAssertEqual(source.label, "来源，/设计项目/画册/封面")
        XCTAssertEqual(fields["inspectorName"].label, "名称，封面草稿.pdf")
        captureWindow(window, named: "T024 交换到左栏后检查器跟随")
        direction.click()
        XCTAssertTrue(app.menuItems["目标  /示例文件"].waitForExistence(timeout: 5), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
    }
}
