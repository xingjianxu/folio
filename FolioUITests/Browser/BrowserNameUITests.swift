import XCTest

final class BrowserNameUITests: XCTestCase {
    @MainActor
    func testCreateInEmptyFolderRenameConflictAndMultiSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let field = app.textFields["itemName"]
        let rows = window.outlineRows
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 8), window.debugDescription)
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(field.waitForExistence(timeout: 4), app.debugDescription)
        app.typeText("Artwork")
        app.typeKey(.return, modifierFlags: [])
        let folder = rows.containing(.staticText, identifier: "Artwork").firstMatch
        XCTAssertTrue(folder.wait(for: \.isSelected, toEqual: true, timeout: 6), window.debugDescription)
        XCTAssertEqual(rows.count, 1)
        captureWindow(window, named: "T070 空目录新建文件夹后选中")

        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.textFields["commandQuery"].waitForExistence(timeout: 4))
        app.buttons["新建文件"].click()
        XCTAssertTrue(field.waitForExistence(timeout: 4), app.debugDescription)
        app.typeText("Draft.txt")
        app.buttons["confirmItemName"].click()
        let draft = rows.containing(.staticText, identifier: "Draft.txt").firstMatch
        XCTAssertTrue(draft.wait(for: \.isSelected, toEqual: true, timeout: 6), window.debugDescription)
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(folder.isSelected)
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Draft.txt")), Data())

        let originalRow = draft.frame
        app.typeKey(.return, modifierFlags: [])
        XCTAssertFalse(field.waitForExistence(timeout: 0.5))
        app.typeKey(.F2, modifierFlags: [])
        XCTAssertTrue(field.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertEqual(window.sheets.count, 0)
        XCTAssertTrue(originalRow.contains(CGPoint(x: field.frame.midX, y: field.frame.midY)))
        XCTAssertEqual(field.value as? String, "Draft.txt")
        app.typeText("Updated")
        XCTAssertEqual(field.value as? String, "Updated.txt")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Artwork")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["itemNameError"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(field.value as? String, "Artwork")
        captureWindow(window, named: "T070 改名冲突保留输入")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("A.txt")
        XCTAssertEqual(field.value as? String, "A.txt", window.debugDescription)
        app.typeKey(.return, modifierFlags: [])
        let renamed = rows.containing(.staticText, identifier: "A.txt").firstMatch
        XCTAssertTrue(field.waitForNonExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(renamed.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(renamed.wait(for: \.isSelected, toEqual: true, timeout: 6), window.debugDescription)
        XCTAssertFalse(draft.exists)
        XCTAssertLessThan(renamed.frame.midY, folder.frame.midY)
        XCTAssertEqual(rows.count, 2)
        captureWindow(window, named: "T070 修正后只保留一个结果并选中")

        XCUIElement.perform(withKeyModifiers: .shift) { folder.click() }
        XCTAssertTrue(renamed.isSelected && folder.isSelected)
        app.menuBars.menuBarItems["File"].click()
        let rename = app.menuBars.menuItems["重命名…"]
        XCTAssertTrue(rename.exists, app.debugDescription)
        XCTAssertFalse(rename.isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(field.exists)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted(),
                       ["A.txt", "Artwork"])
    }

    @MainActor
    func testInvalidNameAndCancelAtNarrowWidth() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data("original".utf8).write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-FolioTestWindowSizes"]
        app.launchEnvironment["FOLIO_TEST_DATA_DIR"] = fixture.data.path
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Keep.txt"].waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 520)
        defer { resizeWindow(window, toWidth: 720) }
        app.typeKey("n", modifierFlags: [.command, .option])
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["confirmItemName"].isEnabled)
        app.typeText("bad/name")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["itemNameError"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(field.value as? String, "bad/name")
        captureWindow(window, named: "T070 窄窗非法名称")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Keep.txt")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["此文件夹中已有同名项目，请换一个名称。"].waitForExistence(timeout: 5),
                      app.debugDescription)
        XCTAssertEqual(field.value as? String, "Keep.txt")
        captureWindow(window, named: "T070 窄窗同名文件")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path), ["Keep.txt"])
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Keep.txt")), Data("original".utf8))
    }

    @MainActor
    func testFilteredCreateRevealsExactResultBeyondFirstFuzzyMatch() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "First Z.txt"))
        for index in 0..<300 {
            try Data().write(to: fixture.directory.appending(path: "Item \(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["First Z.txt"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        app.typeText("first")
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForExistence(timeout: 4))
        app.typeKey("n", modifierFlags: [.command, .option])
        XCTAssertTrue(app.textFields["itemName"].waitForExistence(timeout: 4))
        app.typeText("Z.txt")
        app.typeKey(.return, modifierFlags: [])
        let result = window.outlineRows.containing(.staticText, identifier: "Z.txt").firstMatch
        XCTAssertTrue(result.wait(for: \.isSelected, toEqual: true, timeout: 8), window.debugDescription)
        XCTAssertFalse(window.staticTexts["filterQuery"].exists)
        XCTAssertTrue(window.frame.contains(result.frame))
        captureWindow(window, named: "T070 清除过滤并定位至末尾的精确结果")
    }
}
