import XCTest

extension XCUIElement {
    @MainActor func fileHeader(_ title: String) -> XCUIElement {
        outlines.buttons[title].firstMatch
    }
}

@MainActor
final class FileTableHeaderUITests: XCTestCase {
    func testEmptyTableKeepsLayoutWhenFirstItemAppearsAndResetsToAutomatic() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        let name = window.fileHeader("名称")
        let kind = window.fileHeader("类型")
        let size = window.fileHeader("大小")
        XCTAssertTrue(name.waitForExistence(timeout: 4), window.debugDescription)
        let original = name.frame.width
        let divider = name.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5))
        divider.click(forDuration: 0.2, thenDragTo: divider.withOffset(.init(dx: -60, dy: 0)))
        let resized = name.frame.width
        XCTAssertEqual(resized, original - 60, accuracy: 2)
        let start = kind.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.4, thenDragTo: size.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertGreaterThan(kind.frame.minX, size.frame.minX)
        try Data([1]).write(to: fixture.directory.appending(path: "First.txt"))
        XCTAssertTrue(window.outlineRows.staticTexts["First.txt"].waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 720)
        XCTAssertEqual(name.frame.width, resized, accuracy: 1)
        XCTAssertGreaterThan(kind.frame.minX, size.frame.minX)
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["列表列设置…"].click()
        app.buttons["恢复默认"].click()
        XCTAssertTrue(app.buttons["saveListColumns"].waitForNonExistence(timeout: 3))
        XCTAssertLessThan(kind.frame.minX, size.frame.minX)
        resizeWindow(window, toWidth: 900)
        XCTAssertEqual(name.frame.width, original, accuracy: 1)
    }

    func testResizeReorderAndFitWithoutSorting() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["--test-sort-group-items", "-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 900)
        let name = window.fileHeader("名称")
        let kind = window.fileHeader("类型")
        let size = window.fileHeader("大小")
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(kind.waitForExistence(timeout: 3), window.outlines.firstMatch.debugDescription)
        let original = name.frame
        let kindFrame = kind.frame
        let sizeFrame = size.frame
        let y = notes.frame.midY
        let divider = name.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5))
        divider.click(forDuration: 0.15, thenDragTo: divider.withOffset(.init(dx: 40, dy: 0)))
        XCTAssertEqual(name.frame.width, original.width + 40, accuracy: 2, window.outlines.firstMatch.debugDescription)
        XCTAssertEqual(kind.frame.minX, kindFrame.minX + 40, accuracy: 2)
        XCTAssertEqual(kind.frame.width, kindFrame.width, accuracy: 1)
        XCTAssertEqual(size.frame.width, sizeFrame.width, accuracy: 1)
        XCTAssertEqual(notes.frame.midY, y, accuracy: 1)
        let next = name.frame.width
        name.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5)).doubleClick()
        XCTAssertLessThan(name.frame.width, next)
        XCTAssertEqual(kind.frame.width, kindFrame.width, accuracy: 1)
        let start = kind.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.4, thenDragTo: size.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertGreaterThan(kind.frame.minX, size.frame.minX)
        XCTAssertEqual(notes.frame.midY, y, accuracy: 1)
        captureWindow(window, named: "原生列调宽与重排")
    }
}
