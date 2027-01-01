import XCTest

final class DeleteUITests: XCTestCase {
    @MainActor
    func testShiftTogglesFileAndContextMenusAndDeletesOnlyAfterConfirmation() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let first = fixture.directory.appending(path: "Selected.txt")
        let second = fixture.directory.appending(path: "Other.txt")
        try Data("selected".utf8).write(to: first)
        try Data("other".utf8).write(to: second)
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let selected = window.outlineRows.staticTexts["Selected.txt"]
        let other = window.outlineRows.staticTexts["Other.txt"]
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        selected.click()

        let confirm = app.buttons["confirmDelete"]
        func checkPermanentConfirmation(for name: String, file: URL) {
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.staticTexts["永久删除 · 1 项，无法恢复"].exists)
            XCTAssertTrue(app.staticTexts[name].exists)
            XCTAssertFalse(app.checkBoxes["includePermanentDelete"].exists)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }

        app.menuBars.menuBarItems["File"].click()
        let normal = app.menuBars.menuItems["删除…（⌘⌫）"]
        let permanent = app.menuBars.menuItems["永久删除…（⇧⌘⌫）"]
        XCTAssertTrue(normal.waitForExistence(timeout: 5), "文件菜单初始项")
        XCTAssertTrue(normal.isHittable, "按 Shift 前应显示普通删除")
        XCTAssertFalse(permanent.exists && permanent.isHittable, "按 Shift 前应隐藏替代项")
        XCUIElement.perform(withKeyModifiers: .shift) {
            XCTAssertTrue(permanent.isHittable, "按住 Shift 后应显示永久删除")
            XCTAssertFalse(normal.exists && normal.isHittable, "按住 Shift 后应隐藏普通删除")
        }
        XCTAssertTrue(normal.isHittable, "松开 Shift 后应恢复普通删除")
        XCUIElement.perform(withKeyModifiers: .shift) { permanent.click() }
        checkPermanentConfirmation(for: "Selected.txt", file: first)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))

        other.rightClick()
        let alternate = window.menuItems["永久删除…"]
        let trash = window.menuItems["移入废纸篓…"]
        XCTAssertTrue(trash.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(trash.isHittable)
        XCUIElement.perform(withKeyModifiers: .shift) {
            XCTAssertTrue(alternate.isHittable, window.debugDescription)
        }
        XCTAssertTrue(trash.isHittable)
        XCUIElement.perform(withKeyModifiers: .shift) { alternate.click() }
        checkPermanentConfirmation(for: "Other.txt", file: second)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))

        selected.click()
        app.typeKey(.delete, modifierFlags: [.command, .shift])
        checkPermanentConfirmation(for: "Selected.txt", file: first)
        XCTAssertTrue(confirm.isEnabled)
        confirm.click()
        XCTAssertTrue(selected.waitForNonExistence(timeout: 12), window.debugDescription)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertEqual(try Data(contentsOf: second), Data("other".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.data.appending(path: "Studio/Selected.txt").path))
    }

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
