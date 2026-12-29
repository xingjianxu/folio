import XCTest

final class LocationTabUITests: XCTestCase {
    @MainActor
    func testSameNameTabsSwitchIndependentlyAndClosingPreservesActiveLocation() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let add = window.buttons["newLocationTab"]
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        window.buttons["newTaskTab"].click()
        XCTAssertEqual(tabs.count, 1)
        add.click()
        XCTAssertEqual(tabs.count, 2)
        let first = tabs.element(boundBy: 0)
        let second = tabs.element(boundBy: 1)
        XCTAssertNotEqual(first.identifier, second.identifier)
        XCTAssertEqual(first.label, second.label)
        XCTAssertEqual(second.value as? String, "已选中")
        let closeFirst = first.identifier.replacingOccurrences(of: "locationTab.", with: "locationTab.close.")
        captureWindow(window, named: "T015 两级标签与同名位置")

        window.buttons["sidebar.cover"].click()
        let cover = window.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        window.buttons["editPath"].click()
        let editor = window.textFields["pathEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3), window.debugDescription)
        app.typeText("draft")
        first.click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(window.buttons["breadcrumb.root"].waitForExistence(timeout: 3))
        XCTAssertTrue(window.staticTexts["Report.pdf"].exists)
        XCTAssertFalse(cover.exists)
        second.click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        captureWindow(window, named: "T015 切回封面")

        let originalFrame = first.frame
        XCTAssertFalse(window.buttons[closeFirst].exists)
        first.hover()
        XCTAssertTrue(window.buttons[closeFirst].waitForExistence(timeout: 3), "悬停第一个位置标签后应出现关闭按钮")
        XCTAssertEqual(first.frame, originalFrame)
        window.buttons[closeFirst].click()
        XCTAssertEqual(tabs.count, 1)
        XCTAssertFalse(window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'locationTab.close.'")).firstMatch.exists)
        XCTAssertTrue(add.exists)
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        XCTAssertTrue(cover.exists)
        captureWindow(window, named: "T015 关闭非活动位置后保留标签行")

        add.click()
        XCTAssertTrue(window.buttons["breadcrumb.root"].waitForExistence(timeout: 3))
        let closeSecond = second.identifier.replacingOccurrences(of: "locationTab.", with: "locationTab.close.")
        window.buttons[closeSecond].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertEqual(tabs.count, 1)
    }
}
