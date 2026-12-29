import XCTest

@MainActor
final class SessionRestoreUITests: XCTestCase {
    func testRelaunchBothTabLevelsAndReturnFromRemovedLocation() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let child = fixture.directory.appending(path: "Artwork")
        try files.createDirectory(at: child, withIntermediateDirectories: false)
        try Data().write(to: child.appending(path: "Draft.pdf"))
        for name in ["Blue.txt", "Green.txt"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let blue = rows.staticTexts["Blue.txt"]
        let green = rows.staticTexts["Green.txt"]
        let draft = rows.staticTexts["Draft.pdf"]
        func tabs(_ name: String) -> XCUIElementQuery {
            window.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND NOT identifier BEGINSWITH %@", name + ".", name + ".close."
            ))
        }
        XCTAssertTrue(green.waitForExistence(timeout: 7))
        green.click()
        app.typeText("blue")
        XCTAssertTrue(green.waitForNonExistence(timeout: 5))
        XCTAssertTrue(blue.exists)
        window.buttons["newTaskTab"].click()
        XCTAssertTrue(green.waitForExistence(timeout: 5))
        window.buttons["newLocationTab"].click()
        let artwork = rows.staticTexts["Artwork"]
        XCTAssertTrue(artwork.waitForExistence(timeout: 5))
        artwork.doubleClick()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        captureWindow(window, named: "T079 退出前第二任务的第二位置")
        app.terminate()
        try files.removeItem(at: child)
        app.launch()
        let home = window.buttons["returnToStart"]
        XCTAssertTrue(home.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertTrue(window.staticTexts["位置不可用"].exists)
        XCTAssertFalse(draft.exists)
        expandTaskTabs(in: window)
        XCTAssertEqual(tabs("taskTab").count, 2)
        XCTAssertEqual(tabs("locationTab").count, 2)
        XCTAssertEqual(tabs("locationTab").element(boundBy: 1).value as? String, "已选中")
        captureWindow(window, named: "T079 重开后位置不可用")
        home.click()
        XCTAssertTrue(green.waitForExistence(timeout: 5))
        XCTAssertFalse(files.fileExists(atPath: child.path))
        captureWindow(window, named: "T079 返回起始目录")
        tabs("taskTab").element(boundBy: 0).click()
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(blue.exists)
        XCTAssertFalse(green.exists)
        captureWindow(window, named: "T079 第一任务恢复筛选")
        app.typeKey(.escape, modifierFlags: [])
        let selection = rows.containing(.staticText, identifier: "Green.txt").firstMatch
        XCTAssertTrue(selection.wait(for: \.isSelected, toEqual: true, timeout: 5))
        captureWindow(window, named: "T079 清除筛选恢复原选区")
    }

    func testRelaunchRestoresScrolledDirectoryAndHistory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for index in 1...60 {
            try Data().write(to: folder.appending(path: "File\(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let library = window.outlineRows.staticTexts["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 7))
        library.doubleClick()
        let first = window.outlineRows.staticTexts["File1.txt"]
        let last = window.outlineRows.staticTexts["File60.txt"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.click()
        app.typeKey(.end, modifierFlags: [])
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let previous = last.frame.midY
        captureWindow(window, named: "T079 退出前滚至目录末尾")
        app.terminate()
        app.launch()
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 7), window.debugDescription)
        XCTAssertEqual(last.frame.midY, previous, accuracy: 2)
        captureWindow(window, named: "T079 重开保持滚动位置")
        window.buttons["goBack"].click()
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        captureWindow(window, named: "T079 返回历史位置")
    }
}
