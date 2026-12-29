import XCTest

final class NavigationHistoryUITests: XCTestCase {
    @MainActor
    func testParentArrowNavigatesOneLevelAndRecordsHistory() {
        let app = launchFolio(location: "cover")
        let window = app.windows.firstMatch
        let back = window.toolbars.buttons["goBack"]
        let parent = window.toolbars.buttons["toolbar-parent"]
        XCTAssertTrue(window.staticTexts["封面草稿.pdf"].waitForExistence(timeout: 5))
        XCTAssertFalse(back.isEnabled)
        XCTAssertTrue(parent.isEnabled)

        parent.click()
        XCTAssertTrue(window.staticTexts["旅行照片.jpg"].waitForExistence(timeout: 5))
        XCTAssertTrue(back.isEnabled)
        back.click()
        XCTAssertTrue(window.staticTexts["封面草稿.pdf"].waitForExistence(timeout: 5))

        parent.click()
        XCTAssertTrue(window.staticTexts["旅行照片.jpg"].waitForExistence(timeout: 5))
        parent.click()
        XCTAssertTrue(window.staticTexts["Notes.md"].waitForExistence(timeout: 5))
        XCTAssertFalse(parent.isEnabled)
    }

    @MainActor
    func testBreadcrumbAndSidebarShareToolbarHistory() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let back = window.toolbars.buttons["goBack"]
        let forward = window.toolbars.buttons["goForward"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertFalse(back.isEnabled)
        XCTAssertFalse(forward.isEnabled)

        window.buttons["sidebar.cover"].click()
        window.buttons["breadcrumb.projects"].click()
        XCTAssertTrue(window.staticTexts["Notes.md"].exists)
        back.click()
        XCTAssertTrue(window.staticTexts["封面草稿.pdf"].exists)
        XCTAssertEqual(window.buttons["sidebar.cover"].value as? String, "已选中")
        window.buttons["sidebar.unreadable"].click()
        XCTAssertTrue(window.buttons["retryDirectoryLoad"].exists)
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        XCTAssertTrue(forward.isEnabled)
        captureWindow(window, named: "T011 失败后保留封面和前进历史")

        forward.click()
        XCTAssertFalse(window.buttons["retryDirectoryLoad"].exists)
        XCTAssertTrue(window.staticTexts["Notes.md"].exists)
        XCTAssertFalse(forward.isEnabled)
        back.click()
        window.buttons["sidebar.pages"].click()
        XCTAssertTrue(window.staticTexts["内页草稿.pdf"].exists)
        XCTAssertFalse(forward.isEnabled)
        captureWindow(window, named: "T011 改去内页后前进不可用")
    }
}
