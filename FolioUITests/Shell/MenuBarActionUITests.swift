import AppKit
import XCTest

@MainActor
final class MenuBarActionUITests: XCTestCase {
    private func start() throws -> XCUIApplication {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        addTeardownBlock { @MainActor in fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Draft.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["--test-menu-bar"])
        addTeardownBlock { @MainActor in app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.outlineRows.staticTexts["Artwork"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.statusItems.firstMatch.waitForExistence(timeout: 8))
        return app
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "T256 " + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testExistingWindowShelfAndRecentLocation() throws {
        let app = try start()
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Artwork"]
        folder.doubleClick()
        XCTAssertTrue(window.outlineRows.staticTexts["Draft.txt"].waitForExistence(timeout: 5))
        let item = app.statusItems.firstMatch
        item.click()
        XCTAssertTrue(app.buttons["编辑菜单栏"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["menu.search"].exists)
        XCTAssertFalse(app.buttons["menu.favorites"].exists)
        app.buttons["menu.shelf"].click()
        XCTAssertTrue(app.buttons["shelfCollect"].waitForExistence(timeout: 5), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        item.click()
        app.buttons["menu.recent"].click()
        let path = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'menu.recent.'")).firstMatch
        XCTAssertTrue(path.waitForExistence(timeout: 6), app.debugDescription)
        capture("保留原地址的最近位置")
        path.click()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.containing(.button, identifier: "toggleSplitPane").count, 1)
    }

    func testEditMenuAndQuitFolio() throws {
        let app = try start()
        let item = app.statusItems.firstMatch
        item.click()
        XCTAssertTrue(app.buttons["编辑菜单栏"].waitForExistence(timeout: 8))
        app.buttons["编辑菜单栏"].click()
        XCTAssertFalse(app.checkBoxes["快速收藏"].exists)
        app.checkBoxes["最近位置"].click()
        app.buttons["menu.move.shelf.-1"].click()
        app.buttons["完成"].click()
        XCTAssertFalse(app.buttons["menu.recent"].exists)
        XCTAssertLessThan(app.buttons["menu.shelf"].frame.minY, app.buttons["menu.inbox"].frame.minY)
        capture("暂存区上移并隐藏最近位置")
        app.buttons["退出 Folio"].click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
    }
}
