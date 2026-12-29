import XCTest

final class SidebarNavigationUITests: XCTestCase {
    @MainActor
    func testSelectionFollowsSuccessfulNavigationAndSurvivesCollapseAndFailure() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"]
        app.launch()
        let window = app.windows.firstMatch
        let root = window.buttons["sidebar.root"]
        let cover = window.buttons["sidebar.cover"]
        let pages = window.buttons["sidebar.pages"]
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        XCTAssertEqual(root.value as? String, "已选中")
        XCTAssertTrue(window.staticTexts["Report.pdf"].exists)

        cover.click()
        XCTAssertTrue(window.staticTexts["封面草稿.pdf"].waitForExistence(timeout: 3))
        XCTAssertEqual(cover.value as? String, "已选中")
        XCTAssertNotEqual(root.value as? String, "已选中")
        XCTAssertFalse(window.staticTexts["Report.pdf"].exists)

        pages.click()
        let draft = window.staticTexts["内页草稿.pdf"]
        XCTAssertTrue(draft.waitForExistence(timeout: 3))
        XCTAssertEqual(pages.value as? String, "已选中")
        XCTAssertNotEqual(cover.value as? String, "已选中")
        XCTAssertFalse(window.staticTexts["封面草稿.pdf"].exists)
        attach(window, "T008 - 切换到内页")

        let tree = window.buttons["sidebar.section.tree"]
        tree.click()
        XCTAssertTrue(pages.waitForNonExistence(timeout: 3))
        XCTAssertTrue(draft.exists)
        attach(window, "T008 - 折叠目录树")
        tree.click()
        XCTAssertTrue(pages.waitForExistence(timeout: 3))
        XCTAssertEqual(pages.value as? String, "已选中")

        let unreadable = window.buttons["sidebar.unreadable"]
        unreadable.click()
        XCTAssertTrue(window.buttons["retryDirectoryLoad"].waitForExistence(timeout: 3))
        XCTAssertTrue(draft.exists)
        XCTAssertEqual(pages.value as? String, "已选中")
        XCTAssertNotEqual(unreadable.value as? String, "已选中")
        attach(window, "T008 - 读取失败保留内页")

        root.click()
        XCTAssertTrue(window.staticTexts["Report.pdf"].waitForExistence(timeout: 3))
        XCTAssertFalse(window.buttons["retryDirectoryLoad"].exists)
        XCTAssertEqual(root.value as? String, "已选中")
    }

    @MainActor
    private func attach(_ window: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "\(name)（\(Int(window.frame.width)) × \(Int(window.frame.height)) pt）"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
