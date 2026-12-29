import XCTest

@MainActor
final class ItemPinUITests: XCTestCase {
    func testMenuShortcutAndDragLeaveFileOrderIntact() {
        continueAfterFailure = false
        let app = launchFolio()
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let notes = rows["Notes.md"]
        let report = rows["Report.pdf"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        XCTAssertFalse(window.menuButtons["manualOrderMenu"].exists)
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)
        notes.click()
        report.rightClick()
        XCTAssertFalse(app.menuItems["上移"].exists)
        XCTAssertFalse(app.menuItems["下移"].exists)
        app.menuItems["置顶"].click()
        let pin = window.buttons["sidebar.pin.Report.pdf"]
        XCTAssertTrue(pin.waitForExistence(timeout: 4))
        XCTAssertFalse(window.buttons["sidebar.pin.Notes.md"].exists)
        XCTAssertFalse(window.images["pinnedBadge.Report.pdf"].exists)
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)

        report.click()
        app.typeKey("p", modifierFlags: [.option, .command])
        XCTAssertTrue(pin.waitForNonExistence(timeout: 4))
        app.typeKey("p", modifierFlags: [.option, .command])
        XCTAssertTrue(pin.waitForExistence(timeout: 4))
        let center = CGVector(dx: 0.5, dy: 0.5)
        report.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.2, thenDragTo: notes.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.4
        )
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)
        reverseNameSort(in: app)
        let ordered = NSPredicate { _, _ in report.exists && notes.exists && report.frame.midY < notes.frame.midY }
        expectation(for: ordered, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(pin.exists)
        report.rightClick()
        app.menuItems["取消置顶"].click()
        XCTAssertTrue(pin.waitForNonExistence(timeout: 4))
        XCTAssertLessThan(report.frame.midY, notes.frame.midY)
    }
}
