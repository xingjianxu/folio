import XCTest

@MainActor
final class SelectionToolUITests: XCTestCase {
    func testExtensionInvertUndoAndRestoreAfterReplacement() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.jpg", "B.JPG", "C.txt", ".Hidden.jpg"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let rows = window.outlineRows
        func selected() -> [String] {
            rows.allElementsBoundByIndex.filter(\.isSelected).compactMap { $0.staticTexts.firstMatch.value as? String }
        }
        func choose(_ title: String) {
            app.menuBars.menuBarItems["浏览"].click()
            if title == "选择相同扩展名" { app.menuBars.menuItems["按相似属性选择"].hover() }
            let item = app.menuBars.menuItems[title]
            XCTAssertTrue(item.waitForExistence(timeout: 3))
            XCTAssertTrue(item.isEnabled)
            item.click()
        }
        let first = rows.staticTexts["A.jpg"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        choose("选择相同扩展名")
        XCTAssertEqual(selected(), ["A.jpg", "B.JPG"])
        choose("保存选区")
        choose("反选")
        XCTAssertEqual(selected(), ["C.txt"])
        captureWindow(window, named: "T108 反选排除扩展名匹配项与隐藏项")
        choose("撤销选择")
        XCTAssertEqual(selected(), ["A.jpg", "B.JPG"])
        captureWindow(window, named: "T108 撤销恢复两个文件")
        choose("重做选择")
        XCTAssertEqual(selected(), ["C.txt"])
        reverseNameSort(in: app)
        let removed = fixture.directory.appending(path: "B.JPG")
        try FileManager.default.removeItem(at: removed)
        try Data().write(to: fixture.directory.appending(path: "B.png"))
        XCTAssertTrue(rows.staticTexts["B.png"].waitForExistence(timeout: 8))
        XCTAssertTrue(rows.staticTexts["B.JPG"].waitForNonExistence(timeout: 6))
        choose("恢复选区")
        XCTAssertEqual(selected(), ["A.jpg"])
        captureWindow(window, named: "T108 反序后恢复跳过同一行的新文件")
    }

    func testSelectAllAcrossThreePages() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for i in 0..<260 {
            try Data().write(to: fixture.directory.appending(path: "File\(i).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let initial = window.outlineRows.staticTexts["File3.txt"].firstMatch
        XCTAssertTrue(initial.wait(for: \.isHittable, toEqual: true, timeout: 10))
        initial.click()
        let row = window.outlineRows.containing(.staticText, identifier: "File3.txt").firstMatch
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 4))
        let summary = window.staticTexts["browserSummary"]
        summary.assertBrowserCounts("共 260 项 · 已选 1 项目")
        app.typeKey("a", modifierFlags: .command)
        captureWindow(window, named: "T108 三页结果快捷键后")
        summary.assertBrowserCounts("共 260 项 · 已选 260 项目")
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems["撤销选择"].click()
        summary.assertBrowserCounts("共 260 项 · 已选 1 项目")
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems["重做选择"].click()
        summary.assertBrowserCounts("共 260 项 · 已选 260 项目")
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems["反选"].click()
        summary.assertBrowserCounts("共 260 项")
        XCTAssertFalse((summary.value as? String)?.contains("已选") == true)
        app.menuBars.menuBarItems["Edit"].click()
        app.menuBars.menuItems["Select All"].click()
        captureWindow(window, named: "T108 编辑菜单三页全选")
        summary.assertBrowserCounts("共 260 项 · 已选 260 项目")
    }
}
