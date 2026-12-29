import XCTest

@MainActor
final class BrowserCalendarUITests: XCTestCase {
    func testScheduleAcrossMonthsThenReadDateInList() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "A.txt")
        let bytes = Data("Calendar fixture".utf8)
        try bytes.write(to: file)
        try fixture.start()
        try fixture.seedLibrary(["fields": [
            ["key": "due", "title": "截止日期", "type": "date"],
            ["key": "sent", "title": "送达时间", "type": "datetime", "readOnly": true]
        ]])
        let preferences = #"{"version":1,"values":{"views.hoverPreview":true}}"#
        try Data(preferences.utf8).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.containing(.staticText, identifier: "A.txt").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        let calendar = Calendar(identifier: .gregorian)
        let next = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date())?.end)
        let last = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: next))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let elements = window.descendants(matching: .any)
        let card = elements["calendarCard.A.txt"].firstMatch
        func show(_ title: String) {
            window.menuButtons["browserViewMenu"].click()
            app.menuItems[title].click()
        }
        func field(_ title: String) {
            elements["calendarField"].firstMatch.click()
            app.menuItems[title].click()
        }
        func drag(to target: XCUIElement) {
            let center = CGVector(dx: 0.5, dy: 0.5)
            XCTAssertTrue(card.waitForExistence(timeout: 5), window.debugDescription)
            XCTAssertTrue(target.waitForExistence(timeout: 5), window.debugDescription)
            card.coordinate(withNormalizedOffset: center).click(
                forDuration: 0.25, thenDragTo: target.coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.5)
        }
        func day(_ date: Date) -> XCUIElement {
            window.staticTexts["calendarDay." + formatter.string(from: date)]
        }
        func expectCard(_ value: String) {
            let predicate = NSPredicate(format: "value == %@", value)
            let wait = XCTNSPredicateExpectation(predicate: predicate, object: card)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 5), .completed, window.debugDescription)
        }
        show("日历")
        XCTAssertTrue(elements["calendarReadOnly"].firstMatch.waitForExistence(timeout: 5))
        field("截止日期")
        expectCard("未排期")
        drag(to: day(last))
        expectCard(formatter.string(from: last))
        captureWindow(window, named: "T213 从未排期移到月末")
        drag(to: day(next))
        expectCard(formatter.string(from: next))
        captureWindow(window, named: "T213 跨月拖到下月首日")
        show("列表")
        XCTAssertTrue(row.staticTexts[formatter.string(from: next)].waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(row.isSelected)
        captureWindow(window, named: "T213 列表回读截止日期")
        row.staticTexts[formatter.string(from: next)].hover()
        let preview = window.staticTexts["hoverText"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(preview.value as? String, "Calendar fixture")
        XCTAssertTrue(row.isSelected)
        captureWindow(window, named: "T221 悬停日期列显示对应文件")
        show("日历")
        expectCard(formatter.string(from: next))
        drag(to: window.staticTexts["calendarUnscheduled"])
        expectCard("未排期")
        field("送达时间")
        XCTAssertTrue(elements["calendarReadOnly"].firstMatch.waitForExistence(timeout: 5))
        drag(to: day(last))
        expectCard("未排期")
        captureWindow(window, named: "T213 只读日期拒绝拖入")
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
