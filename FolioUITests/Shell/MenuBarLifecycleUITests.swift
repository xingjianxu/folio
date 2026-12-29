import XCTest

@MainActor
final class MenuBarLifecycleUITests: XCTestCase {
    func testCloseLastWindowAndReopenFromStatusItem() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Visible.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["--test-menu-bar"])
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "toggleSplitPane").firstMatch
        let item = app.statusItems.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Visible.txt"].waitForExistence(timeout: 8))
        window.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        app.buttons["打开 Folio"].click()
        XCTAssertTrue(window.outlineRows.staticTexts["Visible.txt"].waitForExistence(timeout: 8))
        item.click()
        app.buttons["关闭菜单栏"].click()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5))
        XCTAssertTrue(window.exists)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
    }
}
