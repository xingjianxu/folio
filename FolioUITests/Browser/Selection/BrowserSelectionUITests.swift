import XCTest

final class BrowserSelectionUITests: XCTestCase {
    @MainActor
    func testClickCommandAndShiftAfterSort() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        let photo = window.staticTexts["Photo 2.jpg"]
        XCTAssertEqual(photo.frame.midY - notes.frame.midY, 20, accuracy: 1)
        let report = window.staticTexts["Report.pdf"]

        func selectedRows() -> [String] {
            window.outlineRows.allElementsBoundByIndex.filter(\.isSelected)
                .map { $0.cells.element(boundBy: 0).staticTexts.firstMatch.value as? String ?? "?" }
        }

        notes.click()
        XCUIElement.perform(withKeyModifiers: .command) { report.click() }
        captureWindow(window, named: "T020 ⌘ 追加")
        XCTAssertEqual(selectedRows(), ["Notes.md", "Report.pdf"], window.debugDescription)
        XCUIElement.perform(withKeyModifiers: .command) { notes.click() }
        XCTAssertEqual(selectedRows(), ["Report.pdf"])

        reverseNameSort(in: app)
        XCTAssertEqual(selectedRows(), ["Report.pdf"])
        XCUIElement.perform(withKeyModifiers: .shift) { photo.click() }
        captureWindow(window, named: "T020 反序 Shift 选区")
        XCTAssertEqual(selectedRows(), ["Report.pdf", "Photo 10.jpg", "Photo 2.jpg"])
    }

    @MainActor
    func testDragSelectionFromEmptySpace() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let report = window.staticTexts["Report.pdf"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        let start = report.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 60))
        let end = window.staticTexts["Photo 10.jpg"].coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: end)
        captureWindow(window, named: "T020 从空白处框选")
        XCTAssertEqual(window.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count, 2, window.debugDescription)
    }
}
