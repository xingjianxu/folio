import XCTest

final class BrowserDirectoryUITests: XCTestCase {
    @MainActor
    func testEmptyDirectoryAndReadFailureShowDifferentStates() {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"]

        app.launchEnvironment["FOLIO_TEST_BROWSER_LOCATION"] = "empty"
        app.launch()
        let empty = app.staticTexts["此文件夹为空"]
        let retry = app.buttons["retryDirectoryLoad"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertFalse(retry.exists)
        attachScreenshot(of: app, named: "T002 - 空目录")
        app.terminate()

        app.launchEnvironment["FOLIO_TEST_BROWSER_LOCATION"] = "unreadable"
        app.launch()
        let failure = app.staticTexts["无法读取目录"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.exists)
        XCTAssertFalse(empty.exists)
        retry.click()
        XCTAssertTrue(failure.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "retryDirectoryLoad").count, 1)
        attachScreenshot(of: app, named: "T002 - 读取失败后重试")
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let window = app.windows.firstMatch
        guard window.exists else {
            XCTFail("Folio 窗口未出现，无法保存验收截图。")
            return
        }
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "\(name)（\(Int(window.frame.width)) × \(Int(window.frame.height)) pt）"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
