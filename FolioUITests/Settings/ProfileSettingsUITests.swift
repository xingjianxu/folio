import AppKit
import XCTest

final class ProfileSettingsUITests: XCTestCase {
    @MainActor
    func testSidebarToggleSharesTitleBarAndRestoresSearch() {
        continueAfterFailure = false
        let app = launchFolio()
        defer { app.terminate() }
        let window = openPreferences(in: app)
        let toggle = sidebarToggle(in: window)
        XCTAssertTrue(toggle.isHittable, "The sidebar toggle should be visible in the toolbar.")
        let close = window.buttons[XCUIIdentifierCloseWindow]
        XCTAssertTrue(close.exists)
        XCTAssertEqual(toggle.frame.midY, close.frame.midY, accuracy: 5)

        let search = window.textFields["settings-query"]
        let setting = window.checkBoxes["general.restoreWindows"]
        defer { if !search.isHittable && toggle.isHittable { toggle.click() } }
        toggle.click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 4), "Collapsing should hide the settings search.")
        XCTAssertTrue(setting.isHittable, "The selected settings page should remain available.")
        toggle.click()
        XCTAssertTrue(search.waitForExistence(timeout: 4), "Expanding should restore the settings search.")
        XCTAssertTrue(search.isHittable, "The restored search should be usable.")
        XCTAssertTrue(setting.isHittable, "Expanding should keep the selected settings page.")
    }

    @MainActor
    func testHistoryButtonsLeadSettingsDetailInTitleBar() {
        continueAfterFailure = false
        let app = launchFolio()
        defer { app.terminate() }
        let window = openPreferences(in: app)
        window.selectSettingsPage("外观")

        let back = window.toolbars.buttons["后退"]
        let forward = window.toolbars.buttons["前进"]
        let close = window.buttons[XCUIIdentifierCloseWindow]
        XCTAssertTrue(back.isEnabled, "Visiting Appearance should enable Back.")
        XCTAssertFalse(forward.isEnabled, "Forward should be disabled at the end of history.")
        XCTAssertEqual(back.frame.midY, close.frame.midY, accuracy: 5)
        XCTAssertEqual(forward.frame.midY, close.frame.midY, accuracy: 5)
        XCTAssertGreaterThan(back.frame.minX, window.buttons["settings-filter"].frame.maxX)
        XCTAssertLessThan(back.frame.midX, forward.frame.midX)
        XCTAssertLessThan(forward.frame.maxX, window.frame.midX)

        back.click()
        XCTAssertTrue(window.checkBoxes["general.restoreWindows"].waitForExistence(timeout: 4), "Back should return to General.")
        XCTAssertTrue(forward.isEnabled, "Going back should enable Forward.")
        forward.click()
        XCTAssertTrue(window.buttons["appearance.mode.system"].waitForExistence(timeout: 4), "Forward should return to Appearance.")
        XCTAssertFalse(forward.isEnabled, "Forward should be disabled after returning to the last page.")
    }

    @MainActor
    func testSearchReopensAppearanceSectionAfterManualSwitch() {
        continueAfterFailure = false
        let app = launchFolio()
        defer { app.terminate() }
        let window = openPreferences(in: app)
        let search = window.textFields["settings-query"]
        let height = window.textFields["appearance.sidebarRowHeight"]
        for _ in 0..<2 {
            search.click()
            search.typeText("appearance.sidebarRowHeight")
            window.buttons["result-appearance.sidebarRowHeight"].click()
            XCTAssertTrue(height.waitForExistence(timeout: 4), window.debugDescription)
            XCTAssertTrue(height.isHittable)
            window.radioButtons["主题"].click()
            XCTAssertTrue(window.buttons["导入主题…"].waitForExistence(timeout: 4))
        }
    }

    @MainActor
    func testPageResetKeepsMouseMappingsAndBackRestoresDraft() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = openPreferences(in: app)
        window.selectSettingsPage("鼠标与触控板")
        let gestures = window.checkBoxes["input.pointerGestures"]
        gestures.click()
        window.selectSettingsPage("快捷键")
        let timeout = window.textFields["input.chordTimeoutMilliseconds"]
        timeout.click()
        timeout.typeKey("a", modifierFlags: .command)
        timeout.typeText("825")
        window.selectSettingsPage("通用")
        window.buttons["后退"].click()
        XCTAssertEqual(timeout.value as? String, "825")
        window.buttons["apply-input.chordTimeoutMilliseconds"].click()
        window.buttons["reset-settings-page"].click()
        app.buttons["取消"].click()
        XCTAssertEqual(timeout.value as? String, "825")
        window.buttons["reset-settings-page"].click()
        app.buttons["恢复默认值"].firstMatch.click()
        XCTAssertEqual(timeout.value as? String, "1000")
        window.selectSettingsPage("鼠标与触控板")
        XCTAssertEqual(gestures.value as? Int, 1)
    }

    @MainActor
    func testFileTabStyleSwitchPreservesOpenLocations() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        XCTAssertTrue(main.waitForExistence(timeout: 7), "应显示带标签页的文件窗口")
        main.buttons["newLocationTab"].click()
        let tabs = main.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        let ids = tabs.allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(ids.count, 2)
        let first = main.buttons[ids[0]]
        let second = main.buttons[ids[1]]
        let barTop = main.toolbars.firstMatch.frame.maxY
        let address = main.buttons["editPath"]
        let addressTop = address.frame.minY
        XCTAssertEqual(second.frame.height, 28)
        XCTAssertEqual(second.frame.maxY - barTop, 32)
        let preferences = openPreferences(in: app)
        let search = preferences.textFields["settings-query"]
        search.click()
        search.typeText("appearance.fileTabStyle")
        preferences.buttons["result-appearance.fileTabStyle"].click()
        let picker = preferences.popUpButtons["appearance.fileTabStyle"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3), "应能搜索标签页栏样式")
        XCTAssertEqual(picker.value as? String, "融合式")
        picker.click()
        app.menuItems["悬浮式"].click()
        XCTAssertTrue(preferences.buttons["reset-appearance.fileTabStyle"].waitForExistence(timeout: 3), "应能恢复默认样式")
        XCTAssertEqual(second.frame.height, 24)
        XCTAssertEqual(second.frame.midY - barTop, 16)
        XCTAssertEqual(address.frame.minY, addressTop)
        XCTAssertEqual(tabs.allElementsBoundByIndex.map(\.identifier), ids)
        XCTAssertEqual(second.value as? String, "已选中")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(preferences.waitForNonExistence(timeout: 3))
        let closeID = ids[0].replacingOccurrences(of: "locationTab.", with: "locationTab.close.")
        second.hover()
        XCTAssertFalse(main.buttons[closeID].exists)
        first.hover()
        XCTAssertTrue(main.buttons[closeID].waitForExistence(timeout: 3), "悬浮式应能悬停关闭其他标签")
        XCTAssertEqual(main.buttons[closeID].frame.size, CGSize(width: 20, height: 20))
        main.buttons[closeID].click()
        XCTAssertTrue(first.waitForNonExistence(timeout: 3))
        XCTAssertEqual(second.value as? String, "已选中")
        let reopened = openPreferences(in: app)
        reopened.selectSettingsPage("布局与工具栏")
        reopened.buttons["reset-appearance.fileTabStyle"].click()
        XCTAssertEqual(second.frame.height, 28)
        XCTAssertEqual(address.frame.minY, addressTop)
    }

    @MainActor
    func testSearchEditAndSwitchProfilesThroughJSON() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = openPreferences(in: app)
        captureWindow(window, named: "T243 默认方案")
        let url = fixture.data.appending(path: "settings.json")
        let query = window.textFields["settings-query"]
        query.click()
        query.typeText("appearance.rowH")
        window.buttons["result-appearance.rowHeight"].click()
        let height = window.textFields["appearance.rowHeight"]
        XCTAssertTrue(height.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertTrue(window.buttons["appearance.mode.system"].exists)
        height.click()
        height.typeKey("a", modifierFlags: .command)
        height.typeText("31")
        window.buttons["apply-appearance.rowHeight"].click()
        let reset = window.buttons["reset-appearance.rowHeight"]
        XCTAssertTrue(reset.waitForExistence(timeout: 4), window.debugDescription)
        let before = try Data(contentsOf: url)
        window.buttons["settings-profiles"].click()
        window.buttons["编辑 JSON…"].click()
        let editor = app.textViews["settings-json"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4), app.debugDescription)
        let json = try XCTUnwrap(editor.value as? String)
        XCTAssertFalse(json.contains("appearance.density"))
        XCTAssertTrue(json.contains("appearance.rowHeight"))
        let board = NSPasteboard.general
        defer { board.clearContents() }
        func replaceHeight(_ points: Int) {
            board.clearContents()
            let edited = json.replacingOccurrences(
                of: #""appearance.rowHeight" : 31"#, with: #""appearance.rowHeight" : \#(points)"#
            )
            board.setString(edited, forType: .string)
            editor.click()
            editor.typeKey("a", modifierFlags: .command)
            editor.typeKey("v", modifierFlags: .command)
            app.buttons["保存"].click()
        }
        replaceHeight(97)
        let error = app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'values.appearance.rowHeight'")).firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: url), before)
        captureWindow(window, named: "T243 JSON 字段错误")
        replaceHeight(38)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        window.selectSettingsPage("外观")
        XCTAssertEqual(height.value as? String, "38")
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains(#""appearance.rowHeight" : 38"#))

        window.buttons["settings-profiles"].click()
        window.buttons["新建…"].click()
        let name = app.sheets.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 4), app.debugDescription)
        name.click()
        name.typeText("Studio")
        app.buttons["创建"].click()
        window.selectSettingsPage("外观")
        XCTAssertTrue(reset.waitForNonExistence(timeout: 4))
        XCTAssertEqual(height.value as? String, "20")
        window.buttons["settings-profiles"].click()
        window.popUpButtons["settings-profile"].click()
        app.menuItems["默认"].click()
        window.selectSettingsPage("外观")
        XCTAssertTrue(reset.waitForExistence(timeout: 4))
        XCTAssertEqual(height.value as? String, "38")
        captureWindow(window, named: "T243 搜索并切回原方案")
        reset.click()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 4))
        XCTAssertEqual(height.value as? String, "20")
    }

    @MainActor
    func testInvalidNumberAndResetOnlySelectedGroup() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = openPreferences(in: app)
        window.checkBoxes["general.restoreWindows"].click()
        let url = fixture.data.appending(path: "settings.json")
        let before = try Data(contentsOf: url)
        window.selectSettingsPage("快捷键")
        let timeout = window.textFields["input.chordTimeoutMilliseconds"]
        XCTAssertTrue(timeout.waitForExistence(timeout: 4), window.debugDescription)
        timeout.click()
        timeout.typeKey("a", modifierFlags: .command)
        timeout.typeText("5001")
        timeout.typeKey(.return, modifierFlags: [])
        XCTAssertFalse(window.buttons["apply-input.chordTimeoutMilliseconds"].isEnabled)
        XCTAssertEqual(try Data(contentsOf: url), before)
        captureWindow(window, named: "T243 超出范围禁止应用")
        timeout.click()
        timeout.typeKey("a", modifierFlags: .command)
        timeout.typeText("750")
        window.buttons["apply-input.chordTimeoutMilliseconds"].click()
        window.buttons["settings-filter"].click()
        app.popUpButtons["settings-group"].click()
        app.menuItems["输入"].click()
        app.checkBoxes["仅显示已改项"].click()
        app.buttons["完成"].click()
        XCTAssertFalse(window.buttons["result-general.restoreWindows"].exists)
        XCTAssertFalse(window.buttons["result-input.keyPreset"].exists)
        window.buttons["result-input.chordTimeoutMilliseconds"].click()
        XCTAssertEqual(timeout.value as? String, "750")
        window.buttons["settings-profiles"].click()
        window.menuButtons["settings-reset-group"].click()
        app.menuItems["输入"].click()
        app.buttons["恢复默认值"].firstMatch.click()
        window.selectSettingsPage("快捷键")
        XCTAssertEqual(timeout.value as? String, "1000")
        XCTAssertFalse(window.popUpButtons["input.keyPreset"].exists)
        window.selectSettingsPage("通用")
        XCTAssertEqual(window.checkBoxes["general.restoreWindows"].value as? Int, 0)
        XCTAssertEqual(try Data(contentsOf: url), before)
        window.buttons["reset-general.restoreWindows"].click()
        XCTAssertEqual(window.checkBoxes["general.restoreWindows"].value as? Int, 1)
    }

    @MainActor
    private func openPreferences(in app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 7))
        app.typeKey(",", modifierFlags: .command)
        let window = app.windows["com_apple_SwiftUI_Settings_window"]
        XCTAssertTrue(window.waitForExistence(timeout: 7), "Command-Comma should open Settings.")
        let search = window.textFields["settings-query"]
        if !search.exists {
            sidebarToggle(in: window).click()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5), "The Settings sidebar should be visible.")
        return window
    }

    @MainActor
    private func sidebarToggle(in window: XCUIElement) -> XCUIElement {
        window.toolbars.buttons.matching(NSPredicate(
            format: "label CONTAINS[c] %@ OR label CONTAINS %@ OR label CONTAINS %@",
            "sidebar", "边栏", "側邊欄"
        )).firstMatch
    }
}
