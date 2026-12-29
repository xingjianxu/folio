import XCTest

final class LiveBrowserUITests: XCTestCase {
    @MainActor
    func testDirectorySortFilterAndLocateOnDisk() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        for name in ["Mockup 2.pdf", "Mockup 10.pdf", "作品.txt"] {
            try Data("draft".utf8).write(to: child.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Artwork"]
        XCTAssertTrue(folder.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertFalse(window.staticTexts["Notes.md"].exists)
        folder.doubleClick()
        let two = window.outlineRows.staticTexts["Mockup 2.pdf"]
        let ten = window.outlineRows.staticTexts["Mockup 10.pdf"]
        XCTAssertTrue(two.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertLessThan(two.frame.midY, ten.frame.midY)
        reverseNameSort(in: app)
        expectation(for: NSPredicate { _, _ in two.frame.midY > ten.frame.midY }, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        captureWindow(window, named: "T044 真实子目录逆序")
        two.click()
        app.typeText("zuopin")
        let match = window.outlineRows.staticTexts["作品.txt"]
        XCTAssertTrue(two.waitForNonExistence(timeout: 5))
        XCTAssertTrue(match.exists, window.debugDescription)
        XCTAssertEqual(window.outlineRows.count, 1)
        captureWindow(window, named: "T044 拼音过滤")
        window.buttons["toggleQuickFind"].click()
        XCTAssertTrue(two.waitForExistence(timeout: 5))
        let selected = window.outlineRows.containing(.staticText, identifier: "作品.txt").firstMatch
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 5))
        captureWindow(window, named: "T044 保留完整列表定位")
        app.typeKey(.escape, modifierFlags: [])
        let restored = window.outlineRows.containing(.staticText, identifier: "Mockup 2.pdf").firstMatch
        XCTAssertTrue(restored.wait(for: \.isSelected, toEqual: true, timeout: 5))
        window.buttons["goBack"].click()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
    }

    @MainActor
    func testMissingDirectoryIsVisibleAndRetryLoadsRealFiles() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let missing = fixture.directory.appending(path: "missing")
        try fixture.start(initialDirectory: missing)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let retry = window.buttons["retryDirectoryLoad"]
        XCTAssertTrue(retry.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertTrue(window.staticTexts["无法读取目录"].exists)
        XCTAssertFalse(window.staticTexts["Notes.md"].exists)
        captureWindow(window, named: "目录当前不可用")
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: false)
        try Data().write(to: missing.appending(path: "Actual.txt"))
        retry.click()
        XCTAssertTrue(window.outlineRows.staticTexts["Actual.txt"].waitForExistence(timeout: 12))
        captureWindow(window, named: "目录恢复后重试成功")
    }

    @MainActor
    func testExternalChangePreservesCurrentDirectoryAndSort() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try Data().write(to: child.appending(path: "Before.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Artwork"]
        XCTAssertTrue(folder.waitForExistence(timeout: 7))
        folder.doubleClick()
        let before = window.outlineRows.staticTexts["Before.txt"]
        XCTAssertTrue(before.waitForExistence(timeout: 5))
        reverseNameSort(in: app)
        before.click()
        try Data().write(to: child.appending(path: "After.txt"))
        let after = window.outlineRows.staticTexts["After.txt"]
        XCTAssertTrue(after.waitForExistence(timeout: 12), window.debugDescription)
        XCTAssertLessThan(before.frame.midY, after.frame.midY)
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Before.txt").firstMatch.isSelected)
        captureWindow(window, named: "T048 原目录逆序与选区恢复")

        let movedFile = child.appending(path: "Moved.txt")
        try FileManager.default.moveItem(at: child.appending(path: "Before.txt"), to: movedFile)
        try FileManager.default.removeItem(at: child.appending(path: "After.txt"))
        let moved = window.outlineRows.containing(.staticText, identifier: "Moved.txt").firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 8))
        XCTAssertTrue(after.waitForNonExistence(timeout: 8))
        XCTAssertTrue(moved.wait(for: \.isSelected, toEqual: true, timeout: 5))

        // A different inode at the same path must not inherit the selection.
        let replacement = fixture.root.appending(path: "New.txt")
        try Data("new".utf8).write(to: replacement)
        _ = try FileManager.default.replaceItemAt(movedFile, withItemAt: replacement)
        try Data().write(to: child.appending(path: "Batch.txt"))
        XCTAssertTrue(window.outlineRows.staticTexts["Batch.txt"].waitForExistence(timeout: 8))
        XCTAssertTrue(moved.wait(for: \.isSelected, toEqual: false, timeout: 5), window.debugDescription)
        XCTAssertTrue(moved.exists)
        window.buttons["goBack"].click()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
    }
}
