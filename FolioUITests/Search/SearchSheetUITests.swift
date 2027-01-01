import XCTest

@MainActor
final class SearchSheetUITests: XCTestCase {
    func testCommandSearchChangesResultsSavesRuleAndReopensSearch() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Nested")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try Data("report".utf8).write(to: child.appending(path: "Report.txt"))
        try Data("draft".utf8).write(to: child.appending(path: "Draft.md"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        XCTAssertTrue(window.outlineRows.staticTexts["Nested"].waitForExistence(timeout: 8))
        app.typeKey("p", modifierFlags: [.command, .shift])
        let command = app.textFields["commandQuery"]
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        command.typeText("Draft")
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "完整搜索「Draft」")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), app.debugDescription)
        entry.click()
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 6), app.debugDescription)
        let traverse = app.checkBoxes["fullSearchTraverse"]
        XCTAssertTrue(traverse.waitForExistence(timeout: 4), app.debugDescription)
        traverse.click()

        let draft = app.buttons["fullSearchResult.Draft.md"]
        XCTAssertTrue(draft.waitForExistence(timeout: 6), app.debugDescription)
        captureSearch("T195 命令中心转入当前文件夹完整搜索")
        query.click()
        query.typeKey("a", modifierFlags: .command)
        query.typeText("Report")
        let report = app.buttons["fullSearchResult.Report.txt"]
        XCTAssertTrue(report.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(draft.exists)

        app.buttons["fullSearchConditions"].click()
        let addCondition = app.buttons["addSearchConditionGroup"]
        XCTAssertTrue(addCondition.waitForExistence(timeout: 5), app.debugDescription)
        addCondition.click()
        let condition = app.textFields["searchConditionValue"]
        XCTAssertTrue(condition.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["removeSearchConditionGroup"].click()
        XCTAssertTrue(condition.waitForNonExistence(timeout: 5), app.debugDescription)
        addCondition.click()
        XCTAssertTrue(condition.waitForExistence(timeout: 5), app.debugDescription)
        condition.click()
        condition.typeText("Report")
        XCTAssertTrue(report.waitForExistence(timeout: 6), app.debugDescription)
        captureSearch("T195 组合名称条件后的即时遍历结果")
        let save = app.buttons["saveFullSearch"]
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 7), app.debugDescription)
        save.click()
        let name = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "集合名称")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 4), app.debugDescription)
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Saved Reports")
        XCTAssertEqual(name.value as? String, "Saved Reports")
        app.buttons["保存"].click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 6))
        XCTAssertTrue(window.staticTexts["此集合为空"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(window.buttons["collectionEditRule"].exists)
        let savedCollection = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "sidebar.collection.", "Saved Reports"
        )).firstMatch
        XCTAssertTrue(savedCollection.waitForExistence(timeout: 5), window.debugDescription)
        captureWindow(window, named: "T195 搜索规则保存为当前工作空间的智能集合")

        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(query.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["closeFullSearch"].click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(savedCollection.exists)
    }

    func testSavedSearchReopensWithFreshResultsAndCanBeRemoved() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let first = fixture.directory.appending(path: "Report.txt")
        let second = fixture.directory.appending(path: "Report2.txt")
        try Data("report".utf8).write(to: first)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        XCTAssertTrue(window.outlineRows.staticTexts["Report.txt"].waitForExistence(timeout: 8))
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Report")
        app.checkBoxes["fullSearchTraverse"].click()
        XCTAssertTrue(app.buttons["fullSearchResult.Report.txt"].waitForExistence(timeout: 8))
        let menu = app.menuButtons["savedSearchMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 4), app.debugDescription)
        menu.click()
        app.menuItems["保存搜索位置…"].click()
        let name = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "搜索位置名称")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 4), app.debugDescription)
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("My Reports")
        app.buttons["保存"].click()
        XCTAssertTrue(name.waitForNonExistence(timeout: 4))
        app.buttons["closeFullSearch"].click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        try Data("new report".utf8).write(to: second)
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.click()
        let saved = app.menuItems["My Reports"]
        XCTAssertTrue(saved.waitForExistence(timeout: 4), app.debugDescription)
        saved.click()
        XCTAssertTrue(app.buttons["fullSearchResult.Report2.txt"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["fullSearchResult.Report.txt"].exists)
        XCTAssertEqual(query.value as? String, "Report")
        captureSearch("T201 重新打开搜索位置后显示新增的匹配文件")
        menu.click()
        app.menuItems["移除此搜索位置…"].click()
        app.buttons["移除"].click()
        XCTAssertTrue(app.buttons["移除"].waitForNonExistence(timeout: 5))
        menu.click()
        XCTAssertTrue(app.menuItems["保存搜索位置…"].waitForExistence(timeout: 4))
        XCTAssertFalse(saved.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(try Data(contentsOf: first), Data("report".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("new report".utf8))
    }

    private func captureSearch(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
