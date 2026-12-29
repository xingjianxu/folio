import XCTest

@MainActor
final class MetadataSearchAcceptanceUITests: XCTestCase {
    func testExplicitIndexRebuildFindsExternalMoveAndDropsOfflineHits() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let indexed = fixture.directory.appending(path: "Indexed")
        let other = fixture.directory.appending(path: "Other")
        for directory in [indexed, other] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        let original = indexed.appending(path: "StageScan Original.txt")
        let renamed = indexed.appending(path: "StageScan Renamed.txt")
        let unindexed = other.appending(path: "StageScan Outside.txt")
        let data = Data("the original remains unchanged".utf8)
        try data.write(to: original)
        try Data("ordinary browse must not index this".utf8).write(to: unindexed)

        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.firstMatch
        XCTAssertTrue(main.outlineRows.staticTexts["Indexed"].waitForExistence(timeout: 8))
        XCTAssertTrue(main.outlineRows.staticTexts["Other"].exists)

        let settings = openIndexSettings(app)
        let empty = settings.staticTexts["index-settings-no-directories"]
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        let directory = settings.textFields["index-settings-directory"]
        directory.click()
        directory.typeText(indexed.path)
        settings.buttons["index-settings-add"].click()
        waitForCompletedScan(settings)
        captureWindow(settings, named: "T200 仅批准 Indexed 目录")
        settings.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))

        startSearch(app)
        let first = app.buttons["fullSearchResult.StageScan Original.txt"]
        let outside = app.buttons["fullSearchResult.StageScan Outside.txt"]
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(outside.exists)
        app.buttons["closeFullSearch"].click()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))

        try FileManager.default.moveItem(at: original, to: renamed)
        let reopened = openIndexSettings(app)
        let rebuild = reopened.buttons["重建索引…"]
        XCTAssertTrue(rebuild.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        rebuild.click()
        let confirm = app.buttons["重建索引"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4), app.debugDescription)
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        waitForCompletedScan(reopened)
        reopened.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(reopened.waitForNonExistence(timeout: 5))

        startSearch(app)
        let moved = app.buttons["fullSearchResult.StageScan Renamed.txt"]
        XCTAssertTrue(moved.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(outside.exists)
        captureWindow(main, named: "T200 重建后只返回授权目录中的新路径")

        app.buttons["closeFullSearch"].click()
        XCTAssertTrue(moved.waitForNonExistence(timeout: 5))
        let offline = other.appending(path: "Offline")
        try FileManager.default.moveItem(at: indexed, to: offline)
        startSearch(app)
        let finished = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "0 项结果", "0 项结果")
        ).firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(moved.exists)
        captureWindow(main, named: "T200 目录不可用后跳过过期记录")
        XCTAssertEqual(try Data(contentsOf: offline.appending(path: renamed.lastPathComponent)), data)
    }

    private func openIndexSettings(_ app: XCUIApplication) -> XCUIElement {
        app.typeKey(",", modifierFlags: .command)
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 8), app.debugDescription)
        window.selectSettingsPage("索引")
        XCTAssertTrue(window.textFields["index-settings-directory"].waitForExistence(timeout: 7))
        return window
    }

    private func waitForCompletedScan(_ window: XCUIElement) {
        let completed = window.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND (label CONTAINS %@ OR value CONTAINS %@)",
            "index-settings-progress", "已完成", "已完成"
        )).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 12), window.debugDescription)
    }

    private func startSearch(_ app: XCUIApplication) {
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 6), app.debugDescription)
        query.click()
        query.typeText("StageScan")
    }
}
