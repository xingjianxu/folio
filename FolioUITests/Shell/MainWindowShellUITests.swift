import XCTest

final class MainWindowShellUITests: XCTestCase {
    @MainActor
    func testDefaultWindowShowsOneFileListAndNativeToolbar() {
        let app = launchBrowser()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertEqual(window.frame.width, 720, accuracy: 2)
        XCTAssertEqual(window.frame.height, 480, accuracy: 2)

        let notes = window.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertEqual(window.staticTexts.matching(identifier: "Notes.md").count, 1)
        XCTAssertFalse(window.toolbars.buttons["reverseSortOrder"].exists)
        XCTAssertTrue(window.toolbars.buttons["toggleInspector"].exists)
        XCTAssertFalse(window.staticTexts["windowInspectorTitle"].exists)
        attach(window, named: "T005 - 默认主窗口")

        app.menuBars.menuBarItems["View"].click()
        let reverseSort = app.menuBars.menuItems["反转名称排序"]
        XCTAssertTrue(reverseSort.isEnabled)
        reverseSort.click()
        let report = window.staticTexts["Report.pdf"]
        let reversed = NSPredicate { _, _ in report.frame.midY < notes.frame.midY }
        expectation(for: reversed, evaluatedWith: window)
        waitForExpectations(timeout: 5)
    }

    @MainActor
    func testClosingInspectorReturnsWidthToTheFileArea() {
        let app = launchBrowser()
        let window = app.windows.firstMatch
        let notes = window.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        let fileList = window.outlines.containing(.staticText, identifier: "Notes.md").firstMatch
        guard fileList.exists else {
            XCTFail("Could not locate the browser list.\n\(window.debugDescription)")
            return
        }

        let initialFrame = fileList.frame
        let inspectorButton = window.toolbars.buttons["toggleInspector"]
        inspectorButton.click()
        let inspectorTitle = window.staticTexts["windowInspectorTitle"]
        XCTAssertTrue(inspectorTitle.waitForExistence(timeout: 5))
        let narrowed = NSPredicate { _, _ in fileList.frame.width < initialFrame.width - 100 }
        expectation(for: narrowed, evaluatedWith: window)
        waitForExpectations(timeout: 5)
        attach(window, named: "T005 - 检查器展开")

        inspectorButton.click()
        let restored = NSPredicate { _, _ in
            !inspectorTitle.exists && abs(fileList.frame.maxX - initialFrame.maxX) <= 2
        }
        expectation(for: restored, evaluatedWith: window)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(fileList.frame.width, initialFrame.width, accuracy: 2)
        attach(window, named: "T005 - 检查器关闭")
    }

    @MainActor
    private func launchBrowser() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"]
        app.launch()
        return app
    }

    @MainActor
    private func attach(_ window: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "\(name)（\(Int(window.frame.width)) × \(Int(window.frame.height)) pt）"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
