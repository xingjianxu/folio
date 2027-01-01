import XCTest

final class HiddenItemsUITests: XCTestCase {
    @MainActor
    func testShortcutRevealsDotAndFlaggedEntriesOnlyInActivePane() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let names = ["Visible.txt", ".Notes", "Flagged.txt"]
        for name in names {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        var flagged = fixture.directory.appending(path: names[2])
        var values = URLResourceValues()
        values.isHidden = true
        try flagged.setResourceValues(values)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let labels = window.outlineRows.staticTexts
        let dot = labels[".Notes"]
        let summary = window.staticTexts["browserSummary"]
        XCTAssertTrue(labels["Visible.txt"].waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertEqual(window.outlineRows.count, 1)
        XCTAssertTrue((summary.value as? String)?.hasPrefix("共 1 项") == true)
        XCTAssertFalse((summary.value as? String)?.contains("隐藏") == true)
        captureWindow(window, named: "T100 默认隐藏点号文件和系统隐藏文件")

        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(labels.matching(identifier: "Visible.txt").element(boundBy: 1).waitForExistence(timeout: 5))
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(dot.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(window.outlineRows.count, 4)
        XCTAssertTrue(labels["Flagged.txt"].exists)
        XCTAssertTrue((summary.value as? String)?.hasPrefix("共 3 项") == true)
        XCTAssertFalse((summary.value as? String)?.contains("隐藏") == true)
        dot.click()
        captureWindow(window, named: "T100 双栏仅当前栏显示全部")
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(dot.waitForNonExistence(timeout: 5))
        XCTAssertEqual(window.outlineRows.count, 2)
        XCTAssertTrue((summary.value as? String)?.hasPrefix("共 1 项") == true)
        XCTAssertFalse((summary.value as? String)?.contains("已选") == true)
        captureWindow(window, named: "T100 再次隐藏时移除不可见选区")

        for name in names {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(name.utf8))
        }
        flagged.removeAllCachedResourceValues()
        XCTAssertEqual(try flagged.resourceValues(forKeys: [.isHiddenKey]).isHidden, true)
    }

    @MainActor
    func testHiddenOnlyFolderAndExternalRename() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let dot = fixture.directory.appending(path: ".Draft")
        try Data().write(to: dot)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let show = window.buttons["显示隐藏项目"]
        XCTAssertTrue(show.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertFalse(window.staticTexts["此文件夹为空"].exists)
        captureWindow(window, named: "T100 仅有隐藏项时提供显示入口")
        show.click()
        let draft = window.outlineRows.staticTexts[".Draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        try FileManager.default.moveItem(at: dot, to: fixture.directory.appending(path: "Draft"))
        XCTAssertTrue(window.outlineRows.staticTexts["Draft"].waitForExistence(timeout: 7))
        let summary = window.staticTexts["browserSummary"]
        XCTAssertFalse((summary.value as? String)?.contains("隐藏") == true)
        captureWindow(window, named: "T100 外部改名后更新可见数量")
    }
}
