import XCTest

@MainActor
final class ShortcutUITests: XCTestCase {
    func testBracketModifiersChooseHistoryTabOrPane() {
        continueAfterFailure = false
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let cover = window.outlineRows.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        app.typeKey("t", modifierFlags: .command)
        window.buttons["sidebar.cover"].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(notes.waitForExistence(timeout: 4))
        app.typeKey("]", modifierFlags: .command)
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
        app.typeKey("[", modifierFlags: [.shift, .command])
        XCTAssertTrue(notes.waitForExistence(timeout: 4))
        XCTAssertFalse(window.buttons["goForward"].isEnabled)
        app.typeKey("]", modifierFlags: [.shift, .command])
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
        window.buttons["toggleSplitPane"].click()
        let marker = window.descendants(matching: .any)["activePaneMarker"]
        XCTAssertTrue(marker.waitForExistence(timeout: 4))
        XCTAssertEqual(marker.label, "当前浏览面板：右栏")
        app.typeKey("]", modifierFlags: [.option, .command])
        XCTAssertEqual(marker.label, "当前浏览面板：左栏")
    }

    func testSettingsToggleTakesEffectInExistingWindow() {
        let app = launchFolio()
        let notes = app.windows.firstMatch.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        let query = app.textFields["commandQuery"]
        for enabled in [true, false] {
            app.typeKey(",", modifierFlags: .command)
            let settings = app.settingsWindow
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.selectSettingsPage("快捷键")
            let toggle = settings.checkBoxes["input.systemCommandCenter"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 4))
            XCTAssertEqual(toggle.value as? Int, enabled ? 0 : 1)
            toggle.click()
            XCTAssertEqual(toggle.value as? Int, enabled ? 1 : 0)
            captureWindow(settings, named: enabled ? "T251 启用系统快捷键" : "T251 关闭系统快捷键")
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(settings.waitForNonExistence(timeout: 3))
            notes.click()
            app.typeKey("k", modifierFlags: [.command, .option, .control])
            if enabled {
                XCTAssertTrue(query.waitForExistence(timeout: 4))
                app.typeKey(.escape, modifierFlags: [])
                XCTAssertTrue(query.waitForNonExistence(timeout: 3))
            } else {
                XCTAssertFalse(query.exists)
            }
        }
    }

    func testChordsInputPriorityAndOptInSystemCommandCenter() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let json = """
        {"version":1,"values":{"input.shortcuts":{"removed":[],"added":[
          {"action":"reverseSort","scope":"browser","keys":"⌥⌘J R"},
          {"action":"commandCenter","scope":"browser","keys":"⌥⌘J K"}]},"input.chordTimeoutMilliseconds":3000,
                               "input.systemCommandCenter":true}}
        """
        try Data(json.utf8).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let a = window.outlineRows.staticTexts["A.txt"]
        let b = window.outlineRows.staticTexts["B.txt"]
        XCTAssertTrue(a.waitForExistence(timeout: 8))
        a.click()
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        app.typeKey("j", modifierFlags: [.command, .option])
        app.typeKey("r", modifierFlags: [])
        expectation(for: NSPredicate { _, _ in a.frame.midY > b.frame.midY }, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        captureWindow(window, named: "T251 连续键反转列表")
        app.typeKey("r", modifierFlags: [.control, .command])
        expectation(for: NSPredicate { _, _ in a.frame.midY < b.frame.midY }, evaluatedWith: app)
        waitForExpectations(timeout: 5)

        let query = app.textFields["commandQuery"]
        let global: XCUIElement.KeyModifierFlags = [.control, .option, .command]
        window.buttons["editPath"].click()
        let editor = window.textFields["pathEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("draft")
        app.typeKey("k", modifierFlags: global)
        XCTAssertFalse(query.exists)
        XCTAssertEqual(editor.value as? String, "draft")
        captureWindow(window, named: "T251 路径编辑保留输入")
        window.buttons["cancelPath"].click()
        a.click()
        app.typeKey("j", modifierFlags: [.command, .option])
        app.typeKey("k", modifierFlags: [])
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(query.waitForNonExistence(timeout: 3))

        a.click()
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        finder.typeKey("k", modifierFlags: global)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        XCTAssertTrue(query.waitForExistence(timeout: 4), app.debugDescription)
        captureWindow(app.windows["commandCenter"], named: "系统快捷键唤起命令中心")
        // Switching away while the panel is key should cancel it and leave
        // the originating browser able to reclaim the opt-in system shortcut.
        finder.activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        XCTAssertTrue(query.waitForNonExistence(timeout: 3), "切换应用后应关闭命令中心")
        finder.typeKey("k", modifierFlags: global)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "失焦后应能再次唤起原窗口")
        XCTAssertTrue(query.waitForExistence(timeout: 4), "失焦后应能再次唤起命令中心")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(query.waitForNonExistence(timeout: 3))
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems.matching(identifier: "选择模式").firstMatch.hover()
        app.menuBars.menuItems["专业选择"].click()
        // A remains selected from the standard mode. Move focus alone, then add B with Space.
        let mark = window.outlineRows.images["selectionMark.B.txt"]
        XCTAssertTrue(mark.waitForExistence(timeout: 3))
        b.click()
        XCTAssertEqual(mark.label, "未选 B.txt")
        app.typeKey("k", modifierFlags: global)
        app.typeKey(.space, modifierFlags: [])
        XCTAssertFalse(query.exists)
        XCTAssertEqual(mark.label, "已选 B.txt")
        captureWindow(window, named: "T251 专业模式保留空格划选")
    }
}
