import XCTest

final class DeleteUITests: XCTestCase {
    @MainActor
    func testCancelSelectionAndInvalidateAfterExternalChange() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let first = fixture.directory.appending(path: "A.txt")
        let second = fixture.directory.appending(path: "B.txt")
        try Data("keep".utf8).write(to: first)
        try Data("other".utf8).write(to: second)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let a = window.outlineRows.staticTexts["A.txt"]
        let b = window.outlineRows.staticTexts["B.txt"]
        XCTAssertTrue(a.waitForExistence(timeout: 8))
        a.click()
        XCUIElement.perform(withKeyModifiers: .command) { b.click() }
        app.typeKey(.delete, modifierFlags: .command)
        let confirm = app.buttons["confirmDelete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        // The test volume may not have an accessible Trash. Never invoke
        // either action here, even when both files are disposable.
        if app.staticTexts["永久删除 · 2 项，无法恢复"].exists {
            XCTAssertFalse(confirm.isEnabled)
            XCTAssertTrue(app.checkBoxes["includePermanentDelete"].exists)
        } else {
            XCTAssertTrue(app.staticTexts["移入废纸篓 · 2 项，可恢复"].exists, app.debugDescription)
            XCTAssertTrue(confirm.isEnabled)
        }
        captureWindow(window, named: "T072 多选删除风险提示")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 4))
        XCTAssertEqual(try Data(contentsOf: first), Data("keep".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("other".utf8))

        a.click()
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.textFields["commandQuery"].waitForExistence(timeout: 4))
        let delete = app.buttons["删除"]
        XCTAssertTrue(delete.waitForExistence(timeout: 4), app.debugDescription)
        // Commands beyond the fourth row may start below the scroll viewport.
        for _ in 0..<10 {
            if delete.isSelected { break }
            app.typeKey(.downArrow, modifierFlags: [])
        }
        XCTAssertTrue(delete.isSelected)
        captureWindow(window, named: "T072 命令中心滚动至删除")
        app.typeKey(.return, modifierFlags: [])
        let opened = confirm.waitForExistence(timeout: 5)
        captureWindow(window, named: "T072 命令中心开启删除")
        XCTAssertTrue(opened, app.debugDescription)
        let renamed = fixture.directory.appending(path: "C.txt")
        try FileManager.default.moveItem(at: first, to: renamed)
        XCTAssertTrue(app.staticTexts["deleteError"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(confirm.exists)
        captureWindow(window, named: "T072 目录事件使原删除确认失效")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(window.outlineRows.staticTexts["C.txt"].waitForExistence(timeout: 4))
        XCTAssertEqual(try Data(contentsOf: renamed), Data("keep".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("other".utf8))
    }
}
