import XCTest

final class DirectoryWindowUITests: XCTestCase {
    @MainActor
    func testJumpToMiddleAndReverseInPagedDirectory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for index in 0...1536 {
            let name = index == 768 ? "Item 768 needle.txt" : "Item \(index).txt"
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["Item 0.txt"].firstMatch
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let accessed = window.fileHeader("访问时间")
        XCTAssertTrue(accessed.exists)
        XCTAssertTrue((accessed.value as? String ?? "").isEmpty)
        let summary = window.staticTexts["browserSummary"].firstMatch
        func selectionCount(_ expected: Int) throws -> String {
            let prefix = "已选 \(expected) 项，共 1537 项"
            let selection = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (summary.value as? String)?.hasPrefix(prefix) == true
            }, object: summary)
            XCTAssertEqual(XCTWaiter.wait(for: [selection], timeout: 5), .completed,
                           "期待 \(prefix)，实得 \(summary.value ?? "")")
            return try XCTUnwrap(summary.value as? String)
        }
        first.click()
        let initial = try selectionCount(1)
        app.menuBars.menuBarItems["浏览"].click()
        XCTAssertTrue(app.menuBars.menuItems["全选"].isEnabled)
        XCTAssertFalse(app.menuBars.menuItems["反选"].isEnabled)
        XCTAssertTrue(app.menuBars.menuItems["反选及条件选择限 768 项以内"].exists)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("a", modifierFlags: .command)
        _ = try selectionCount(1537)
        let second = window.outlineRows.staticTexts["Item 1.txt"].firstMatch
        let third = window.outlineRows.staticTexts["Item 2.txt"].firstMatch
        XCUIElement.perform(withKeyModifiers: .command) {
            second.click()
            third.click()
        }
        let excluded = try selectionCount(1535)
        captureWindow(window, named: "T123 全选 1537 项并排除两项")
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Item 0.txt").firstMatch.isSelected)
        XCTAssertFalse(window.outlineRows.containing(.staticText, identifier: "Item 1.txt").firstMatch.isSelected)
        XCTAssertFalse(window.outlineRows.containing(.staticText, identifier: "Item 2.txt").firstMatch.isSelected)
        app.typeKey(.end, modifierFlags: [])
        XCTAssertTrue(window.outlineRows.staticTexts["Item 1536.txt"].firstMatch.waitForExistence(timeout: 7))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Item 1536.txt").firstMatch.isSelected)
        app.typeKey(.home, modifierFlags: [])
        XCTAssertTrue(first.waitForExistence(timeout: 7))
        XCTAssertFalse(window.outlineRows.containing(.staticText, identifier: "Item 1.txt").firstMatch.isSelected)
        XCTAssertEqual(summary.value as? String, excluded)
        app.typeKey("c", modifierFlags: [.control, .shift, .command])
        let title = app.descendants(matching: .any)["transferTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        captureWindow(window, named: "T123 确认复制 1535 项")
        let count = String((title.value as? String ?? title.label).filter(\.isNumber))
        XCTAssertEqual(count, "1535")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        first.click()
        XCTAssertEqual(summary.value as? String, initial)
        app.typeText("needle")
        let toggle = window.buttons["toggleQuickFind"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()
        let middle = window.outlineRows.staticTexts["Item 768 needle.txt"].firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Item 769.txt"].firstMatch.waitForExistence(timeout: 7))
        XCTAssertFalse(window.buttons["下一页"].exists)
        captureWindow(window, named: "T054 大目录定位至中部")
        XCTAssertTrue(window.frame.contains(middle.frame))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Item 768 needle.txt").firstMatch.isSelected)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(first.waitForExistence(timeout: 7))
        XCTAssertTrue(window.frame.contains(first.frame))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Item 0.txt").firstMatch.isSelected)
        app.typeKey(.end, modifierFlags: [])
        let last = window.outlineRows.staticTexts["Item 1536.txt"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 7))
        captureWindow(window, named: "T054 直接滚动至末尾")
        XCTAssertTrue(window.frame.contains(last.frame))
        app.typeKey(.home, modifierFlags: [])
        app.typeKey(.end, modifierFlags: [])
        app.typeKey(.home, modifierFlags: [])
        XCTAssertTrue(first.waitForExistence(timeout: 7))
        XCTAssertTrue(window.frame.contains(first.frame))
        XCTAssertTrue(window.frame.contains(window.outlineRows.staticTexts["Item 1.txt"].firstMatch.frame))
        captureWindow(window, named: "T054 快速反向返回首行")
    }
}
