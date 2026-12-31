import XCTest

final class TabOrganizationUITests: XCTestCase {
    @MainActor
    func testReorderAndPinTabs() {
        let prefix = "locationTab"
        let app = launchFolio()
        let window = app.windows.firstMatch
        let add = window.buttons["newLocationTab"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND NOT identifier BEGINSWITH %@", "\(prefix).", "\(prefix).close."
        ))
        XCTAssertEqual(tabs.count, 2)
        let firstID = tabs.element(boundBy: 0).identifier
        let secondID = tabs.element(boundBy: 1).identifier
        let first = window.buttons[firstID]
        let second = window.buttons[secondID]
        XCTAssertEqual(first.label, second.label)
        XCTAssertEqual(second.value as? String, "已选中")

        let center = CGVector(dx: 0.5, dy: 0.5)
        first.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.3, thenDragTo: second.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.4
        )
        XCTAssertTrue(tabs.element(boundBy: 0).wait(for: \.identifier, toEqual: secondID, timeout: 3), "拖动后第二个标签页应排在首位")
        captureWindow(window, named: "T077 \(prefix) 拖动同名标签后保留选中")
        XCTAssertLessThan(second.frame.midX, first.frame.midX)
        XCTAssertEqual(second.value as? String, "已选中")

        second.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.3, thenDragTo: first.coordinate(withNormalizedOffset: center)
        )
        XCTAssertTrue(tabs.element(boundBy: 0).wait(for: \.identifier, toEqual: firstID, timeout: 3), "拖回后应恢复原顺序")
        XCTAssertEqual(second.value as? String, "已选中")

        first.rightClick()
        app.menuItems["新建标签页组…"].click()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3), app.debugDescription)
        field.click()
        field.typeText("A")
        app.buttons["创建"].click()
        XCTAssertTrue(app.buttons["创建"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(first.value as? String, "A")
        XCTAssertEqual(second.value as? String, "已选中")
        second.rightClick()
        app.menuItems["移到「A」"].click()
        XCTAssertEqual(second.value as? String, "已选中，A")

        first.rightClick()
        app.menuItems["固定标签页"].click()
        let closeFirst = firstID.replacingOccurrences(of: "\(prefix).", with: "\(prefix).close.")
        let closeSecond = secondID.replacingOccurrences(of: "\(prefix).", with: "\(prefix).close.")
        XCTAssertFalse(window.buttons[closeFirst].exists)
        XCTAssertEqual(first.value as? String, "已固定，A")
        captureWindow(window, named: "T077 \(prefix) 同组固定项与普通项")
        window.buttons[closeSecond].click()
        XCTAssertEqual(tabs.count, 1)
        add.click()
        XCTAssertTrue(first.exists)
        XCTAssertEqual(first.value as? String, "已固定，A")
        XCTAssertFalse(second.exists)
        first.rightClick()
        XCTAssertFalse(window.menuItems["关闭标签页"].isEnabled)
        captureWindow(window, named: "T087 固定标签页的关闭操作不可用")
        app.menuItems["取消固定"].click()
        XCTAssertTrue(tabs.element(boundBy: 1).wait(for: \.identifier, toEqual: firstID, timeout: 3), "取消固定后再定位已移到末尾的标签页")
        first.hover()
        XCTAssertTrue(window.buttons[closeFirst].waitForExistence(timeout: 3), "取消固定后应能悬停关闭标签页")
        XCTAssertEqual(window.buttons[closeFirst].frame.size, CGSize(width: 20, height: 20))
        first.rightClick()
        app.menuItems["移出标签页组"].click()
        XCTAssertEqual(first.value as? String, "")
        captureWindow(window, named: "T077 \(prefix) 取消固定并移出标签页组")
        first.rightClick()
        window.menuItems["关闭标签页"].click()
        XCTAssertTrue(first.waitForNonExistence(timeout: 3))
        XCTAssertEqual(tabs.count, 1)
    }
}
