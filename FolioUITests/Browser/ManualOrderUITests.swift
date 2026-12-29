import XCTest

final class ManualOrderUITests: XCTestCase {
    @MainActor
    func testPinMoveAndRestoreAutomaticSort() {
        let app = launchFolio()
        let window = app.windows.firstMatch

        let notes = window.staticTexts["Notes.md"]
        let photoTen = window.staticTexts["Photo 10.jpg"]
        let report = window.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(photoTen.exists)
        XCTAssertTrue(report.exists)
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)

        // Pin Report.pdf via the column header manual order menu.
        report.click()
        let menu = window.menuButtons["manualOrderMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.click()
        let pinItem = app.menuItems["置顶所选"]
        XCTAssertTrue(pinItem.waitForExistence(timeout: 3))
        pinItem.click()

        let pinnedBadge = window.images["pinnedBadge.Report.pdf"]
        XCTAssertTrue(pinnedBadge.waitForExistence(timeout: 3))
        waitForOrder(above: report, below: notes, in: app)
        captureWindow(window, named: "T181 - 置顶项目位于顶部")

        // Reversing automatic sort keeps pinned Report.pdf on top while reversing unpinned rows.
        reverseNameSort(in: app)
        waitForOrder(above: photoTen, below: notes, in: app)
        XCTAssertLessThan(report.frame.midY, photoTen.frame.midY)
        captureWindow(window, named: "T181 - 反转排序保留置顶")

        // Clear all pins.
        menu.click()
        let clearPins = app.menuItems["取消全部置顶"]
        XCTAssertTrue(clearPins.waitForExistence(timeout: 3))
        clearPins.click()
        XCTAssertTrue(pinnedBadge.waitForNonExistence(timeout: 3))

        // Move Photo 10.jpg above Report.pdf (entering manual order mode), then restore automatic sort.
        photoTen.click()
        menu.click()
        let moveUp = app.menuItems["上移"]
        XCTAssertTrue(moveUp.waitForExistence(timeout: 3))
        moveUp.click()
        waitForOrder(above: photoTen, below: report, in: app)
        captureWindow(window, named: "T181 - 手动上移结果")

        menu.click()
        let restoreAuto = app.menuItems["恢复自动排序"]
        XCTAssertTrue(restoreAuto.waitForExistence(timeout: 3))
        restoreAuto.click()
        waitForOrder(above: report, below: photoTen, in: app)
        captureWindow(window, named: "T181 - 恢复自动排序")
    }

    @MainActor
    private func waitForOrder(above first: XCUIElement, below second: XCUIElement, in app: XCUIApplication) {
        let ordered = NSPredicate { _, _ in
            first.exists && second.exists && first.frame.midY < second.frame.midY
        }
        expectation(for: ordered, evaluatedWith: app)
        waitForExpectations(timeout: 5)
    }
}
