import XCTest

@MainActor
final class BrowserViewUITests: XCTestCase {
    func testSavedSearchViewsFilterResultsWithoutChangingQuery() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for file in ["Report.txt", "Report.md"] {
            try Data().write(to: fixture.directory.appending(path: file))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.outlineRows.staticTexts["Report.txt"].waitForExistence(timeout: 8))
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Report")
        app.checkBoxes["fullSearchTraverse"].click()
        let markdown = app.buttons["fullSearchResult.Report.md"]
        let plain = app.buttons["fullSearchResult.Report.txt"]
        XCTAssertTrue(markdown.waitForExistence(timeout: 8))
        XCTAssertTrue(plain.exists)
        app.menuButtons["savedSearchMenu"].click()
        app.menuItems["保存搜索位置…"].click()
        app.buttons["保存"].click()
        let filter = app.textFields["searchViewFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5), app.debugDescription)
        func save(_ title: String) {
            let menu = app.menuButtons["searchViewMenu"]
            XCTAssertTrue(menu.waitForExistence(timeout: 4), app.debugDescription)
            menu.click()
            app.menuItems["另存视图…"].click()
            let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "视图名称")).firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            field.click()
            field.typeText(title)
            app.buttons["保存"].click()
            XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        }
        save("Reports")
        filter.click()
        filter.typeText("txt")
        XCTAssertTrue(markdown.waitForNonExistence(timeout: 4))
        save("Text")
        app.buttons["namedViewTab.Reports"].click()
        XCTAssertTrue(markdown.waitForExistence(timeout: 4))
        app.buttons["namedViewTab.Text"].click()
        XCTAssertTrue(markdown.waitForNonExistence(timeout: 4))
        XCTAssertTrue(plain.exists)
        XCTAssertEqual(query.value as? String, "Report")
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "T202 已存搜索只筛选当前命中，原查询不变"
        attachment.lifetime = .keepAlways
        add(attachment)
        plain.click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.outlineRows.containing(.staticText, identifier: "Report.txt")
            .firstMatch.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    func testNamedViewsKeepOnlyVisibleSelectionsAndCollapseToMenu() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for file in ["Notes.md", "Photo.jpg", "Report.pdf"] {
            try Data(file.utf8).write(to: fixture.directory.appending(path: file))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let menu = window.menuButtons["browserViewMenu"]
        let list = window.buttons["namedViewTab.List"]
        let photos = window.buttons["namedViewTab.Photos"]
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let photo = window.outlineRows.containing(.staticText, identifier: "Photo.jpg").firstMatch

        func choose(_ title: String) {
            XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 6), window.debugDescription)
            menu.click()
            let item = app.menuItems[title]
            XCTAssertTrue(item.waitForExistence(timeout: 4), app.debugDescription)
            item.click()
        }

        func edit(_ title: String, rename: Bool = false) {
            choose(rename ? "重命名视图…" : "另存视图…")
            let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "视图名称")).firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 4), app.debugDescription)
            field.click()
            if rename {
                let original = field.value as? String ?? ""
                field.typeKey(.rightArrow, modifierFlags: .command)
                for _ in original { field.typeKey(.delete, modifierFlags: []) }
            }
            field.typeText(title)
            XCTAssertEqual(field.value as? String, title)
            app.buttons[rename ? "重命名" : "保存"].click()
            XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        }

        XCTAssertTrue(notes.waitForExistence(timeout: 8))
        edit("List")
        XCTAssertFalse(list.exists)
        notes.click()
        app.typeText("Photo")
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        edit("Images")
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        edit("Photos", rename: true)
        XCTAssertTrue(photos.waitForExistence(timeout: 5))
        list.click()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        XCUIElement.perform(withKeyModifiers: .command) { photo.click() }
        XCTAssertEqual(window.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count, 2)
        captureWindow(window, named: "T202 列表视图选择两个文件")
        photos.click()
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        XCTAssertTrue(photo.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertEqual(window.outlineRows.count, 1)
        captureWindow(window, named: "T202 切换后只保留筛选命中的照片")
        list.click()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(photo.isSelected)
        XCTAssertEqual(window.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count, 1)
        choose("删除视图…")
        app.buttons["删除"].click()
        XCTAssertTrue(list.waitForNonExistence(timeout: 4))
        XCTAssertFalse(photos.exists)
        choose("Photos")
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        XCTAssertTrue(photo.isSelected)
        captureWindow(window, named: "T202 仅剩一个视图，收起切换栏后仍可用菜单切换")
        for file in ["Notes.md", "Photo.jpg", "Report.pdf"] {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: file)), Data(file.utf8))
        }
    }
}
