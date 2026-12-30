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
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        XCTAssertLessThan(cover.frame.midX, report.frame.midX)
        XCTAssertEqual(window.buttons.matching(identifier: "editPath").count, 2)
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
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        XCTAssertLessThan(cover.frame.midX, pages.frame.midX)
        XCTAssertEqual(cover.frame.midY, pages.frame.midY, accuracy: 1)
        let paths = window.buttons.matching(identifier: "editPath")
        XCTAssertEqual(paths.count, 2)
        XCTAssertEqual(paths.element(boundBy: 0).value as? String, "/设计项目/画册/封面")
        XCTAssertEqual(paths.element(boundBy: 1).value as? String, "/设计项目/画册/内页")
        let parents = window.buttons.matching(identifier: "toolbar-parent")
        XCTAssertEqual(parents.count, 2)
        parents.element(boundBy: 0).click()
        XCTAssertTrue(window.staticTexts["旅行照片.jpg"].waitForExistence(timeout: 3))
        XCTAssertEqual(paths.element(boundBy: 0).value as? String, "/设计项目/画册")
        XCTAssertTrue(pages.exists)
        XCTAssertEqual(window.descendants(matching: .any)["activePaneMarker"].label, "当前浏览面板：左栏")
        window.buttons.matching(identifier: "goBack").element(boundBy: 0).click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertTrue(window.buttons["breadcrumb.pages"].exists)
        captureWindow(window, named: "左栏导航后右栏保留当前标签页的地址与列表")
    }
}
