import XCTest

final class CreationUITests: XCTestCase {
    @MainActor
    func testEnterNestedDirectoryAndCorrectOnlyFailedFilePaths() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let projects = fixture.directory.appending(path: "Projects")
        let assets = projects.appending(path: "Folio/Assets")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: false)
        let keep = projects.appending(path: "keep")
        try Data("original".utf8).write(to: keep)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Projects"].waitForExistence(timeout: 8))
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.textFields["itemName"].waitForExistence(timeout: 4))
        app.typeText("Projects/Folio/Assets")
        app.checkBoxes["openAfterCreation"].click()
        captureWindow(window, named: "T096 创建多级目录并进入")
        app.buttons["confirmItemName"].click()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(FileManager.default.fileExists(atPath: assets.path))
        XCTAssertEqual(try Data(contentsOf: keep), Data("original".utf8))
        captureWindow(window, named: "T096 已进入 Assets")

        app.typeKey("n", modifierFlags: [.command, .option])
        let toggle = app.checkBoxes["batchCreation"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        toggle.click()
        let paths = app.textViews["creationPaths"]
        XCTAssertTrue(paths.waitForExistence(timeout: 4), window.debugDescription)
        paths.click()
        app.typeText("Notes\n../Escape\nNotes\nMore/Readme")
        let suffix = app.textFields["creationExtension"]
        suffix.click()
        app.typeText(".txt")
        captureWindow(window, named: "T096 按行批量创建文件")
        app.buttons["confirmItemName"].click()
        XCTAssertTrue(app.staticTexts["itemNameError"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(paths.value as? String, "../Escape\nNotes")
        XCTAssertEqual(try Data(contentsOf: assets.appending(path: "Notes.txt")), Data())
        XCTAssertEqual(try Data(contentsOf: assets.appending(path: "More/Readme.txt")), Data())
        XCTAssertFalse(FileManager.default.fileExists(atPath: projects.appending(path: "Folio/Escape.txt").path))
        captureWindow(window, named: "T096 保留非法路径与重名项")
        paths.click()
        app.typeKey("a", modifierFlags: .command)
        captureWindow(window, named: "T096 全选需修正的路径")
        app.typeText("Fixed\nOther")
        XCTAssertEqual(paths.value as? String, "Fixed\nOther", window.debugDescription)
        app.buttons["confirmItemName"].click()
        XCTAssertTrue(paths.waitForNonExistence(timeout: 6))
        XCTAssertTrue(window.outlineRows.staticTexts["Other.txt"].waitForExistence(timeout: 6))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: assets.path).sorted(),
                       ["Fixed.txt", "More", "Notes.txt", "Other.txt"])
        captureWindow(window, named: "T096 修正后目录结果")
    }
}
