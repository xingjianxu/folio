import XCTest

final class GroupFolderUITests: XCTestCase {
    @MainActor
    func testMoveOnlySelectedItemsAfterCorrectingAnOccupiedName() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let root = fixture.directory
        try files.createDirectory(at: root.appending(path: "Existing"), withIntermediateDirectories: false)
        for name in ["A.txt", "B.txt", "Keep.txt"] {
            try Data(name.utf8).write(to: root.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let a = rows.containing(.staticText, identifier: "A.txt").firstMatch
        let b = rows.containing(.staticText, identifier: "B.txt").firstMatch
        XCTAssertTrue(a.waitForExistence(timeout: 8), window.debugDescription)
        a.click()
        XCUIElement.perform(withKeyModifiers: .command) { b.click() }
        XCTAssertTrue(a.isSelected && b.isSelected)
        app.typeKey("n", modifierFlags: [.command, .shift])
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        app.typeText("Existing")
        app.checkBoxes["moveSelection"].click()
        XCTAssertFalse(app.checkBoxes["batchCreation"].isEnabled)
        captureWindow(window, named: "T098 新建并移入两项")
        app.buttons["confirmItemName"].click()
        XCTAssertTrue(app.staticTexts["itemNameError"].waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.appending(path: "Existing").path), [])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path).sorted(),
                       ["A.txt", "B.txt", "Existing", "Keep.txt"])
        captureWindow(window, named: "T098 目录重名未移动")
        field.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Grouped")
        XCTAssertEqual(field.value as? String, "Grouped")
        XCTAssertTrue(a.isSelected && b.isSelected)
        XCTAssertFalse(rows.containing(.staticText, identifier: "Keep.txt").firstMatch.isSelected)
        app.buttons["confirmItemName"].click()
        let grouped = rows.containing(.staticText, identifier: "Grouped").firstMatch
        XCTAssertTrue(grouped.wait(for: \.isSelected, toEqual: true, timeout: 8), window.debugDescription)
        XCTAssertTrue(a.waitForNonExistence(timeout: 6))
        XCTAssertTrue(b.waitForNonExistence(timeout: 6))
        XCTAssertTrue(rows.staticTexts["Keep.txt"].exists)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path).sorted(), ["Existing", "Grouped", "Keep.txt"])
        for name in ["A.txt", "B.txt"] {
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "Grouped/" + name)), Data(name.utf8))
        }
        XCTAssertEqual(try Data(contentsOf: root.appending(path: "Keep.txt")), Data("Keep.txt".utf8))
        captureWindow(window, named: "T098 已选中新目录且未选项保留")
        app.buttons["jobStatus"].click()
        XCTAssertTrue(app.staticTexts["移入新文件夹"].firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        let report = XCTAttachment(screenshot: app.screenshot())
        report.name = "T098 分项统计"
        report.lifetime = .keepAlways
        add(report)
    }

    @MainActor
    func testPartialMoveShowsActualLocationsAndDoesNotResubmit() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let root = fixture.directory
        let locked = root.appending(path: "Locked.txt")
        let movable = root.appending(path: "Movable.txt")
        try Data("locked".utf8).write(to: locked)
        try Data("move".utf8).write(to: movable)
        try files.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? files.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let first = rows.containing(.staticText, identifier: "Locked.txt").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8), window.debugDescription)
        first.click()
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(rows.containing(.staticText, identifier: "Movable.txt").firstMatch.isSelected)
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.textFields["itemName"].waitForExistence(timeout: 4))
        app.typeText("Some")
        app.checkBoxes["moveSelection"].click()
        app.buttons["confirmItemName"].click()
        let failed = app.staticTexts["groupMoveResult.1"]
        XCTAssertTrue(failed.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue((failed.value as? String)?.contains(locked.path) == true, failed.debugDescription)
        XCTAssertTrue((failed.value as? String)?.contains("原件仍在来源位置") == true, failed.debugDescription)
        let output = root.appending(path: "Some/Movable.txt")
        let completed = app.staticTexts["groupMoveResult.2"]
        XCTAssertTrue((completed.value as? String)?.contains(output.path) == true, completed.debugDescription)
        XCTAssertFalse(app.buttons["confirmItemName"].exists)
        XCTAssertEqual(try Data(contentsOf: locked), Data("locked".utf8))
        XCTAssertEqual(try Data(contentsOf: output), Data("move".utf8))
        XCTAssertFalse(files.fileExists(atPath: movable.path))
        captureWindow(window, named: "T098 部分完成时列出原件和移动结果")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(failed.waitForNonExistence(timeout: 4))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path).sorted(), ["Locked.txt", "Some"])
    }
}
