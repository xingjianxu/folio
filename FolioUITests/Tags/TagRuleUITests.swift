import XCTest

final class TagRuleUITests: XCTestCase {
    @MainActor
    func testLiveRulePreviewsOnlyMatchingFilesAndReadsBackPersistentLabel() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Draft 1.txt", "Draft 2.txt", "Final.txt"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let draft = window.outlineRows.staticTexts["Draft 1.txt"]
        XCTAssertTrue(draft.waitForExistence(timeout: 7))

        let ruleButton = window.buttons["statusTagRules"]
        let terminal = window.buttons["toggleTerminal"]
        XCTAssertTrue(ruleButton.wait(for: \.isHittable, toEqual: true, timeout: 5), window.debugDescription)
        XCTAssertEqual(window.buttons.matching(identifier: "statusTagRules").count, 1)
        XCTAssertEqual(ruleButton.frame.midY, terminal.frame.midY, accuracy: 2)
        XCTAssertLessThan(window.buttons["newTaskTab"].frame.midX, ruleButton.frame.midX)
        XCTAssertLessThan(ruleButton.frame.midX, terminal.frame.midX)
        XCTAssertFalse(window.buttons["sidebar.tag.rules"].exists)
        XCTAssertFalse(window.buttons["sidebar.section.tags"].exists)
        XCTAssertFalse(window.buttons["sidebar.tag.add"].exists)

        let sidebarVisible = draft.frame.minX > window.frame.minX + 100
        if sidebarVisible { app.typeKey("s", modifierFlags: [.option, .command]) }
        expectation(for: NSPredicate { _, _ in draft.frame.minX < window.frame.minX + 100 }, evaluatedWith: window)
        waitForExpectations(timeout: 5)
        ruleButton.click()
        let scope = app.popUpButtons["tag-rule-scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(scope.value as? String, "当前列表已加载的文件（3）")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(scope.waitForNonExistence(timeout: 4))
        if sidebarVisible { app.typeKey("s", modifierFlags: [.option, .command]) }

        draft.click()
        XCUIElement.perform(withKeyModifiers: .command) {
            window.outlineRows.staticTexts["Final.txt"].click()
        }
        window.toolbars.buttons["toggleInspector"].click()
        let close = window.buttons["closeInspector"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(window.descendants(matching: .any)["inspectorTagsSection"].exists)
        XCTAssertFalse(window.buttons["inspectorAddTag"].exists)
        close.click()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        ruleButton.click()
        XCTAssertTrue(scope.waitForExistence(timeout: 5))
        XCTAssertEqual(scope.value as? String, "已选文件（2）")
        let name = app.textFields["tag-rule-target-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), app.debugDescription)
        name.click()
        name.typeText("For Review")
        app.buttons["tag-rule-create-target"].click()

        let match = app.textFields["tag-rule-match-text"]
        match.click()
        match.typeText("draft")
        let preview = app.buttons["tag-rule-preview"]
        let apply = app.buttons["tag-rule-apply"]
        XCTAssertFalse(apply.isEnabled)
        preview.click()
        let pending = app.staticTexts["tag-rule-pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Draft 1.txt"].firstMatch.exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "tag-rule-pending").count, 1)
        captureWindow(window, named: "T167 规则范围与匹配预览")

        apply.click()
        let assigned = app.staticTexts["tag-rule-assigned"]
        XCTAssertTrue(assigned.waitForExistence(timeout: 5), app.debugDescription)
        assertResult("已添加 1 项", in: app)
        apply.click()
        assertResult("已添加 0 项，已有 1 项", in: app)
        captureWindow(window, named: "T167 持久标签读回与重复应用")

        let enabled = app.checkBoxes["tag-rule-enabled"]
        XCTAssertTrue(enabled.exists)
        enabled.click()
        XCTAssertFalse(preview.isEnabled)
        XCTAssertFalse(apply.isEnabled)
        XCTAssertEqual(try String(contentsOf: fixture.directory.appending(path: "Final.txt"), encoding: .utf8), "Final.txt")
    }

    @MainActor
    private func assertResult(_ expected: String, in app: XCUIApplication) {
        let result = app.staticTexts["tag-rule-result"]
        let showsResult = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", expected, expected)
        let assertion = XCTNSPredicateExpectation(predicate: showsResult, object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [assertion], timeout: 5), .completed, result.debugDescription)
    }
}
