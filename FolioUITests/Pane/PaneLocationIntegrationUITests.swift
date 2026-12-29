import XCTest

final class PaneLocationIntegrationUITests: XCTestCase {
    @MainActor
    func testSwitchingLocationTabsLeavesNeighborPathAndFilesIntact() throws {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let cover = window.staticTexts["封面草稿.pdf"]
        let pages = window.staticTexts["内页草稿.pdf"]
        let report = window.staticTexts["Report.pdf"]
        let split = window.buttons["toggleSplitPane"]
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        window.buttons["sidebar.cover"].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        split.click()
        XCTAssertTrue(report.waitForExistence(timeout: 3))
        window.buttons["sidebar.pages"].click()
        XCTAssertTrue(pages.waitForExistence(timeout: 3))
        XCTAssertLessThan(cover.frame.midX, pages.frame.midX)

        let addButtons = window.buttons.matching(identifier: "newLocationTab").allElementsBoundByIndex
        XCTAssertEqual(addButtons.count, 2)
        let addRight = try XCTUnwrap(addButtons.max { $0.frame.midX < $1.frame.midX })
        addRight.click()
        XCTAssertTrue(report.waitForExistence(timeout: 3))
        XCTAssertFalse(pages.exists)
        XCTAssertTrue(window.buttons["breadcrumb.root"].exists)
        XCTAssertFalse(window.buttons["breadcrumb.cover"].exists)
        XCTAssertLessThan(cover.frame.midX, report.frame.midX)
        XCTAssertEqual(window.buttons.matching(identifier: "editPath").count, 1)
        XCTAssertEqual(addButtons[0].frame.midY, addButtons[1].frame.midY, accuracy: 1)
        captureWindow(window, named: "T015 与 T016 右栏新建位置，左栏保留封面")

        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertEqual(tabs.count, 3)
        tabs.element(boundBy: 1).click()
        XCTAssertTrue(pages.waitForExistence(timeout: 3))
        XCTAssertFalse(report.exists)
        XCTAssertTrue(window.buttons["breadcrumb.pages"].exists)
        XCTAssertFalse(window.buttons["breadcrumb.cover"].exists)
        XCTAssertLessThan(cover.frame.midX, pages.frame.midX)
        XCTAssertEqual(cover.frame.midY, pages.frame.midY, accuracy: 1)
        cover.click()
        XCTAssertTrue(window.buttons["breadcrumb.cover"].waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertFalse(window.buttons["breadcrumb.pages"].exists)
        captureWindow(window, named: "T015 与 T016 激活左栏后地址切换到封面")
    }
}
