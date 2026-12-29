import XCTest

@MainActor
final class ConditionalFormattingUITests: XCTestCase {
    func testEditAndDisableWhilePreservingSelectionAndFocus() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.TXT", "C.txt", "D.pdf"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.containing(.staticText, identifier: "browserSummary").firstMatch
        let rows = main.outlineRows
        func badge(_ name: String) -> XCUIElement { rows.images["formatBadge." + name] }
        func openRules() {
            app.typeKey(",", modifierFlags: .command)
            let window = app.settingsWindow
            XCTAssertTrue(window.waitForExistence(timeout: 5))
            window.selectSettingsPage("显示规则")
        }
        XCTAssertTrue(rows.staticTexts["A.txt"].waitForExistence(timeout: 8))
        XCTAssertFalse(badge("A.txt").exists)
        openRules()
        let settings = app.settingsWindow
        settings.checkBoxes["rules.formattingEnabled"].click()
        settings.buttons["rules.formatting"].click()
        let kind = app.popUpButtons["format-condition-0"]
        XCTAssertTrue(kind.waitForExistence(timeout: 4), settings.debugDescription)
        app.buttons["添加规则"].click()
        app.buttons["删除规则"].click()
        XCTAssertTrue(kind.waitForExistence(timeout: 4))
        kind.click()
        app.menuItems["扩展名"].click()
        let save = app.buttons["保存"]
        XCTAssertFalse(save.isEnabled)
        let value = app.textFields["format-value-0"]
        value.click()
        value.typeText("txt")
        XCTAssertTrue(save.isEnabled)
        captureWindow(settings, named: "T247 重点模板与扩展名")
        save.click()
        XCTAssertTrue(badge("B.TXT").waitForExistence(timeout: 5), main.debugDescription)
        XCTAssertFalse(badge("D.pdf").exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        rows.staticTexts["A.txt"].click()
        XCTAssertTrue(badge("A.txt").waitForNonExistence(timeout: 4))
        XCTAssertTrue(rows.containing(.staticText, identifier: "A.txt").firstMatch.isSelected)
        captureWindow(main, named: "T247 原生高亮与未选中匹配项")
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems.matching(identifier: "选择模式").firstMatch.hover()
        app.menuBars.menuItems["专业选择"].click()
        rows.staticTexts["B.TXT"].click()
        XCTAssertTrue(badge("B.TXT").waitForNonExistence(timeout: 4))
        XCTAssertTrue(badge("C.txt").exists)
        XCTAssertEqual(rows.images["selectionMark.A.txt"].label, "已选 A.txt")
        captureWindow(main, named: "T247 专业模式中选中 A 焦点 B")
        openRules()
        settings.checkBoxes["rules.formattingEnabled"].click()
        XCTAssertTrue(badge("C.txt").waitForNonExistence(timeout: 4))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        XCTAssertEqual(rows.images["selectionMark.A.txt"].label, "已选 A.txt")
        captureWindow(main, named: "T247 关闭格式后恢复默认")
    }
}

extension ConditionalFormattingUITests {
    func testGitFolderRuleOverridesOnlyMatchingProperties() async throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let project = fixture.directory.appending(path: "Project")
        for path in [".git/refs/heads", ".git/objects"] {
            try FileManager.default.createDirectory(at: project.appending(path: path), withIntermediateDirectories: true)
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: project.appending(path: ".git/HEAD"))
        try FileManager.default.createDirectory(at: fixture.directory.appending(path: "Other"),
                                                withIntermediateDirectories: false)
        try fixture.start()
        let rules: [[String: Any]] = [
            ["enabled": true, "priority": 8, "scope": "directory", "target": fixture.directory.path,
             "conditions": [["kind": "directory", "value": ""], ["kind": "gitDirty", "value": ""]],
             "style": ["badge": "flag", "name": "pink", "size": "purple"]],
            ["enabled": true, "priority": 1, "scope": "global", "target": "",
             "conditions": [["kind": "directory", "value": ""]],
             "style": ["folder": "filled", "background": "blue", "name": "blue", "face": "bold", "badge": "star"]]
        ]
        let settings: [String: Any] = ["version": 1, "values": ["rules.formatting": rules, "rules.formattingEnabled": true]]
        try JSONSerialization.data(withJSONObject: settings).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.firstMatch
        let rows = main.outlineRows
        let badge = rows.images["formatBadge.Project"]
        XCTAssertTrue(badge.waitForExistence(timeout: 8), main.debugDescription)
        XCTAssertEqual(badge.label, "条件格式 · 星标")
        try Data("draft".utf8).write(to: project.appending(path: "Draft.txt"))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "条件格式 · 旗标"), object: badge)
        await fulfillment(of: [changed], timeout: 12)
        XCTAssertEqual(rows.images["formatBadge.Other"].label, "条件格式 · 星标")
        captureWindow(main, named: "T247 Git 目录高优先级保留背景和字形")
    }
}
