import XCTest

@MainActor
final class BrowserTimelineUITests: XCTestCase {
    func testLiveDateRangesZoomAndRevealOriginal() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = ["Draft.txt", "Print.txt", "Empty.txt"]
        for name in files { try Data(name.utf8).write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        try fixture.seedLibrary(["fields": [
            ["key": "period", "title": "排期", "type": "range", "readOnly": true,
             "ranges": ["Draft.txt": ["2028-02-28", "2028-03-02"], "Print.txt": ["2028-03-02", "2028-03-04"]]]
        ]])
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let draft = window.outlineRows.containing(.staticText, identifier: "Draft.txt").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 8))
        draft.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["时间线"].click()
        let field = window.descendants(matching: .any)["timelineField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let event = window.buttons["timelineEvent.Draft.txt"]
        XCTAssertTrue(event.waitForExistence(timeout: 5), window.debugDescription)
        field.click()
        XCTAssertTrue(app.menuItems["排期"].waitForExistence(timeout: 4), app.debugDescription)
        app.menuItems["排期"].click()
        let match = NSPredicate(format: "value == %@", "2028-02-28 至 2028-03-02")
        let wait = XCTNSPredicateExpectation(predicate: match, object: event)
        XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 5), .completed, window.debugDescription)
        XCTAssertEqual(window.buttons["timelineEvent.Empty.txt"].value as? String, "无时间")
        let printEvent = window.buttons["timelineEvent.Print.txt"]
        XCTAssertTrue(printEvent.exists)
        captureWindow(window, named: "T214 跨月范围与空时间")
        window.radioButtons["月"].click()
        XCTAssertTrue(printEvent.waitForNonExistence(timeout: 4), window.debugDescription)
        XCTAssertTrue(event.exists)
        window.buttons["timelineNext"].click()
        XCTAssertTrue(printEvent.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertEqual(window.buttons.matching(identifier: "timelineEvent.Draft.txt").count, 1)
        printEvent.click()
        captureWindow(window, named: "T214 三月时间线")
        window.buttons["timelineReveal.Print.txt"].click()
        let row = window.outlineRows.containing(.staticText, identifier: "Print.txt").firstMatch
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5), window.debugDescription)
        captureWindow(window, named: "T214 返回列表选中原文件")
        for name in files {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(name.utf8))
        }
    }

    func testSearchTimelineLocatesHit() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Report.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.containing(.staticText, identifier: "Report.txt").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Report")
        app.checkBoxes["fullSearchTraverse"].click()
        XCTAssertTrue(app.buttons["fullSearchResult.Report.txt"].waitForExistence(timeout: 8))
        app.menuButtons["searchViewMenu"].click()
        app.menuItems["时间线"].click()
        let event = app.buttons["timelineEvent.Report.txt"]
        XCTAssertTrue(event.waitForExistence(timeout: 5), app.debugDescription)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "T214 搜索时间线"
        shot.lifetime = .keepAlways
        add(shot)
        event.click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }
}
