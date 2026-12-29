import AppKit
import XCTest

final class LocalPreviewUITests: XCTestCase {
    @MainActor
    func testArrowsFollowSelectionAndRestoreOnDismiss() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let first = "A # 中文.txt"
        let second = "B.txt"
        for name in [first, second] {
            try Data("Quick Look sample for \(name)".utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let rows = app.outlineRows
        let a = rows.containing(.staticText, identifier: first).firstMatch
        let b = rows.containing(.staticText, identifier: second).firstMatch
        XCTAssertTrue(a.waitForExistence(timeout: 8))
        a.click()
        app.typeKey(.space, modifierFlags: [])
        let panel = app.windows["Quick Look"]
        XCTAssertTrue(panel.staticTexts[first].waitForExistence(timeout: 5), app.debugDescription)
        func showsText(_ name: String) -> Bool {
            panel.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Quick Look sample for \(name)"))
                .firstMatch.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(showsText(first))
        captureWindow(panel, named: "T088 空格预览")
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(panel.staticTexts[second].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(b.isSelected)
        XCTAssertTrue(showsText(second))
        captureWindow(panel, named: "T088 方向键跟随选择")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(a.isSelected)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(b.isSelected)
        captureWindow(app.windows["Fixture"], named: "T088 关闭后列表焦点")

        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(panel.staticTexts[second].waitForExistence(timeout: 4))
        let handle = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.025))
        let offset = a.frame.midX - panel.frame.minX + 60
        handle.click(forDuration: 0.2, thenDragTo: handle.withOffset(CGVector(dx: offset, dy: 0)))
        rows.staticTexts[first].click()
        XCTAssertTrue(panel.staticTexts[first].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(a.isSelected)
        XCTAssertTrue(showsText(first))
        panel.buttons["close panel button"].click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(b.isSelected)
    }

    @MainActor
    func testFullScreenAndSpace() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data("Next in full screen".utf8).write(to: fixture.directory.appending(path: "Second.txt"))
        try Data("Read in full screen".utf8).write(to: fixture.directory.appending(path: "Read.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let file = app.outlineRows.staticTexts["Read.txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.click()
        app.typeKey(.space, modifierFlags: [])
        let panel = app.windows["Quick Look"]
        let fullScreen = panel.buttons["full screen window button"]
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 4))
        fullScreen.click()
        let expanded = app.windows.firstMatch
        let size = try XCTUnwrap(NSScreen.main?.frame.size)
        expectation(for: NSPredicate { _, _ in expanded.frame.size == size }, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(expanded.textViews.firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        app.typeKey(.downArrow, modifierFlags: [])
        let next = expanded.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Next in full screen")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 4), app.debugDescription)
        captureWindow(expanded, named: "T088 全屏换项")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.outlineRows.containing(.staticText, identifier: "Read.txt").firstMatch.isSelected)
    }

    @MainActor
    func testRemovedFileUnavailableLinkAndRenameSpaces() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let text = fixture.directory.appending(path: "Draft.txt")
        try Data("Original".utf8).write(to: text)
        try FileManager.default.createSymbolicLink(at: fixture.directory.appending(path: "Link"),
                                                   withDestinationURL: text)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows["Fixture"]
        let file = window.outlineRows.staticTexts["Draft.txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.click()
        app.typeKey(.return, modifierFlags: [])
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("New Draft.txt")
        XCTAssertEqual(field.value as? String, "New Draft.txt")
        let panel = app.windows["Quick Look"]
        XCTAssertFalse(panel.exists)
        captureWindow(window.sheets.firstMatch, named: "T088 改名空格")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        file.click()
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(panel.textViews.firstMatch.waitForExistence(timeout: 5))
        try FileManager.default.removeItem(at: text)
        XCTAssertTrue(file.waitForNonExistence(timeout: 6))
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), app.debugDescription)
        window.outlineRows.staticTexts["Link"].click()
        app.typeKey(.space, modifierFlags: [])
        XCTAssertFalse(panel.waitForExistence(timeout: 1))
        captureWindow(window, named: "T088 移除文件与失效链接")
    }
}
