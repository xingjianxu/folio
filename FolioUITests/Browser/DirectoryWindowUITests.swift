import XCTest

final class DirectoryWindowUITests: XCTestCase {
    @MainActor
    func testPagedDirectoryKeepsNameOrderWhenAccessHeaderIsClicked() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for index in 0...128 {
            let file = fixture.directory.appending(path: "Item \(index).txt")
            try Data().write(to: file)
            let access = timeval(tv_sec: 1_700_000_000 + index, tv_usec: 0)
            XCTAssertEqual(utimes(file.path, [access, access]), 0)
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let first = rows["Item 0.txt"].firstMatch
        let second = rows["Item 1.txt"].firstMatch
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 8), window.debugDescription)
        resizeWindow(window, toWidth: 900)
        let accessed = window.fileHeader("访问时间")
        XCTAssertTrue(accessed.wait(for: \.isHittable, toEqual: true, timeout: 4), window.debugDescription)
        XCTAssertLessThan(first.frame.midY, second.frame.midY)
        accessed.click()
        XCTAssertTrue((accessed.value as? String ?? "").isEmpty)
        XCTAssertLessThan(first.frame.midY, second.frame.midY)
    }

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
        let initial = window.outlineRows.staticTexts["Item 3.txt"].firstMatch
        XCTAssertTrue(initial.wait(for: \.isHittable, toEqual: true, timeout: 10))
        initial.click()
        let row = window.outlineRows.containing(.staticText, identifier: "Item 3.txt").firstMatch
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 4))
        let summary = window.staticTexts["browserSummary"].firstMatch
        summary.assertBrowserCounts("共 1537 项 · 已选 1 项目")
        app.menuBars.menuBarItems["浏览"].click()
        XCTAssertTrue(app.menuBars.menuItems["全选"].isEnabled)
        XCTAssertFalse(app.menuBars.menuItems["反选"].isEnabled)
        XCTAssertTrue(app.menuBars.menuItems["反选及条件选择限 768 项以内"].exists)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("a", modifierFlags: .command)
        summary.assertBrowserCounts("共 1537 项 · 已选 1537 项目")
        let second = window.outlineRows.staticTexts["Item 1.txt"].firstMatch
        let third = window.outlineRows.staticTexts["Item 2.txt"].firstMatch
        XCUIElement.perform(withKeyModifiers: .command) {
            second.click()
            third.click()
        }
        captureWindow(window, named: "T123 全选 1537 项并排除两项")
        summary.assertBrowserCounts("共 1537 项 · 已选 1535 项目")
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Item 0.txt").firstMatch.isSelected)
        XCTAssertFalse(window.outlineRows.containing(.staticText, identifier: "Item 1.txt").firstMatch.isSelected)
        XCTAssertFalse(window.outlineRows.containing(.staticText, identifier: "Item 2.txt").firstMatch.isSelected)
        app.typeKey(.end, modifierFlags: [])
        XCTAssertTrue(window.outlineRows.staticTexts["Item 1536.txt"].firstMatch.waitForExistence(timeout: 7))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Item 1536.txt").firstMatch.isSelected)
        app.typeKey(.home, modifierFlags: [])
        let first = window.outlineRows.staticTexts["Item 0.txt"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 7))
        XCTAssertFalse(window.outlineRows.containing(.staticText, identifier: "Item 1.txt").firstMatch.isSelected)
        summary.assertBrowserCounts("共 1537 项 · 已选 1535 项目")
        app.typeKey("c", modifierFlags: [.control, .shift, .command])
        let title = app.descendants(matching: .any)["transferTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        captureWindow(window, named: "T123 确认复制 1535 项")
        let count = String((title.value as? String ?? title.label).filter(\.isNumber))
        XCTAssertEqual(count, "1535")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        first.click()
        summary.assertBrowserCounts("共 1537 项 · 已选 1 项目")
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
