import AppKit
import XCTest

final class SettingsHistoryUITests: XCTestCase {
    @MainActor
    func testExportImportOnlyAppearanceThenRestoreOneField() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let source = UUID(), target = UUID()
        let url = fixture.data.appending(path: "settings.json")
        let exported = fixture.root.appending(path: "Folio 设置.json")
        try Data("""
        {"version":2,"activeProfile":"\(source)","profiles":[
          {"id":"\(source)","name":"Photo","values":{"appearance.mode":"dark","appearance.density":"comfortable"}},
          {"id":"\(target)","name":"Studio","values":{"input.chordTimeoutMilliseconds":750}}
        ]}
        """.utf8).write(to: url)
        let app = fixture.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 7))
        app.typeKey(",", modifierFlags: .command)
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 7), app.debugDescription)
        window.buttons["settings-profiles"].click()
        let open = window.buttons["历史与交换…"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        open.click()
        app.radioButtons["导出设置"].click()
        let appearance = app.checkBoxes["transfer-外观"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 5), app.debugDescription)
        appearance.click()
        captureWindow(window, named: "T244 只导出外观")
        app.buttons["导出…"].click()
        try go(to: fixture.root, confirm: "导出", in: app)
        let written = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: exported.path)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [written], timeout: 6), .completed, app.debugDescription)
        let archive = try String(contentsOf: exported, encoding: .utf8)
        XCTAssertFalse(archive.contains("appearance.density"))
        XCTAssertTrue(archive.contains("appearance.rowHeight"))
        XCTAssertFalse(archive.contains("input."))
        XCTAssertTrue(appearance.waitForNonExistence(timeout: 5))
        window.popUpButtons["settings-profile"].click()
        app.menuItems["Studio"].click()
        let before = try Data(contentsOf: url)
        open.click()
        app.radioButtons["导入设置"].click()
        app.buttons["选择设置文件…"].click()
        try go(to: exported, confirm: "选择备份", in: app)
        XCTAssertTrue(appearance.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["确认导入"].isEnabled)
        appearance.click()
        captureWindow(window, named: "T244 导入 Studio 前预览")
        XCTAssertEqual(try Data(contentsOf: url), before)
        app.buttons["确认导入"].click()
        XCTAssertTrue(appearance.waitForNonExistence(timeout: 5))
        window.selectSettingsPage("外观")
        let height = window.textFields["appearance.rowHeight"]
        XCTAssertEqual(height.value as? String, "36")
        let mode = window.buttons["appearance.mode.dark"]
        XCTAssertEqual(mode.value as? String, "已选中")
        window.buttons["settings-profiles"].click()
        open.click()
        let restore = app.checkBoxes["history-appearance.mode"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5), app.debugDescription)
        restore.click()
        captureWindow(window, named: "T244 仅恢复外观模式")
        app.buttons["恢复所选项"].click()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        window.selectSettingsPage("外观")
        XCTAssertEqual(window.buttons["appearance.mode.system"].value as? String, "已选中")
        XCTAssertEqual(height.value as? String, "36")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let profiles = try XCTUnwrap(root["profiles"] as? [[String: Any]])
        let values = try XCTUnwrap(profiles.last?["values"] as? [String: Any])
        XCTAssertNil(values["appearance.density"])
        XCTAssertEqual(values["input.chordTimeoutMilliseconds"] as? Int, 750)
        XCTAssertEqual(values["appearance.rowHeight"] as? Int, 36)
        XCTAssertEqual(values["appearance.rowSpacing"] as? Int, 16)
        XCTAssertEqual(values["appearance.sidebarRowHeight"] as? Int, 36)
        XCTAssertEqual(values["appearance.sidebarRowSpacing"] as? Int, 16)
        captureWindow(window, named: "T244 恢复后仍保留行高和间距")
    }

    @MainActor
    func testThemeExchangePreservesSelectionLayoutAndInputInOpenWindow() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Cover.pdf", "Notes.md", "Outline.txt", "Traces.png"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let url = fixture.data.appending(path: "settings.json")
        let before = Data("""
        {"version":1,"values":{
          "input.chordTimeoutMilliseconds":750,"layout.sidebarTree":false,"layout.showSingleSpace":false
        }}
        """.utf8)
        try before.write(to: url)
        let source = fixture.root.appending(path: "Night.json")
        try Data("""
        {"format":"folio-settings","version":1,"values":{
          "appearance.mode":"dark","appearance.accent":"purple","appearance.fontDesign":"monospaced",
          "appearance.fontSize":16,"appearance.material":"thin","appearance.reduceTransparency":true,
          "appearance.reduceMotion":true,"appearance.alternatingRows":true,"appearance.gridLines":true,
          "appearance.rowHeight":42,"appearance.rowSpacing":12,
          "input.chordTimeoutMilliseconds":850,"layout.sidebarTree":true,"layout.sidebarWorkspace":true
        }}
        """.utf8).write(to: source)
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.firstMatch
        let row = main.outlineRows.containing(.staticText, identifier: "Notes.md").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        row.click()
        XCTAssertTrue(row.isSelected)
        let initialHeight = row.frame.height
        XCTAssertEqual(initialHeight, 20, accuracy: 1)
        captureWindow(main, named: "T245 系统原生列表")
        app.typeKey(",", modifierFlags: .command)
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 6))
        window.selectSettingsPage("外观")
        window.radioButtons["主题"].click()
        let load = window.buttons["导入主题…"]
        XCTAssertTrue(load.waitForExistence(timeout: 5), window.debugDescription)
        load.click()
        app.buttons["选择设置文件…"].click()
        try go(to: source, confirm: "选择备份", in: app)
        let confirm = app.buttons["确认导入"]
        let appearance = app.descendants(matching: .any)["theme-preview"].firstMatch
        XCTAssertTrue(appearance.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(confirm.isEnabled)
        XCTAssertFalse(app.checkBoxes["transfer-输入"].exists)
        XCTAssertFalse(app.checkBoxes["transfer-空间与布局"].exists)
        XCTAssertEqual(try Data(contentsOf: url), before)
        captureWindow(window, named: "T245 混合文件只预览外观")
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let profiles = try XCTUnwrap(root["profiles"] as? [[String: Any]])
        let values = try XCTUnwrap(profiles.first?["values"] as? [String: Any])
        XCTAssertEqual(values["layout.sidebarTree"] as? Bool, false)
        XCTAssertNil(values["layout.sidebarWorkspace"])
        XCTAssertNil(values["layout.showSingleSpace"])
        XCTAssertEqual(values["input.chordTimeoutMilliseconds"] as? Int, 750)
        XCTAssertFalse(window.popUpButtons["appearance.density"].exists)
        XCTAssertFalse(window.popUpButtons["appearance.material"].exists)
        XCTAssertFalse(window.checkBoxes["appearance.reduceTransparency"].exists)
        window.radioButtons["文件列表"].click()
        XCTAssertEqual(window.textFields["appearance.rowHeight"].value as? String, "42")
        XCTAssertEqual(window.textFields["appearance.rowSpacing"].value as? String, "12")
        window.radioButtons["侧边栏"].click()
        XCTAssertEqual(window.textFields["appearance.sidebarRowHeight"].value as? String, "26")
        XCTAssertEqual(window.textFields["appearance.sidebarRowSpacing"].value as? String, "8")
        captureWindow(window, named: "T245 新主题即时生效")
        window.radioButtons["主题"].click()
        window.buttons["保存主题…"].click()
        XCTAssertTrue(appearance.waitForExistence(timeout: 5))
        XCTAssertFalse(app.checkBoxes["transfer-输入"].exists)
        app.buttons["导出…"].click()
        try go(to: fixture.root, confirm: "导出", in: app)
        XCTAssertTrue(appearance.waitForNonExistence(timeout: 5))
        let exported = try String(contentsOf: fixture.root.appending(path: "Folio 主题.json"), encoding: .utf8)
        XCTAssertTrue(exported.contains("monospaced") && exported.contains("purple"))
        XCTAssertFalse(exported.contains("appearance.material") || exported.contains("appearance.reduceTransparency"))
        XCTAssertFalse(exported.contains("input.") || exported.contains("layout."))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.isSelected)
        let themedHeight = row.frame.height
        XCTAssertGreaterThanOrEqual(themedHeight, 42)
        XCTAssertGreaterThan(themedHeight, initialHeight)
        captureWindow(main, named: "T245 导入旧主题后保留选区")
        let options = main.toolbars.descendants(matching: .any)["viewOptions"].firstMatch
        options.click()
        XCTAssertFalse(app.menuItems["标准列表"].exists)
        XCTAssertFalse(app.menuItems["紧凑列表"].exists)
        XCTAssertFalse(app.menuItems["跟随主题密度"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCUIElement.perform(withKeyModifiers: .command) {
            row.scroll(byDeltaX: 0, deltaY: 80)
        }
        XCTAssertGreaterThan(row.frame.height, themedHeight)
        options.click()
        app.menuItems["重置列表缩放"].click()
        XCTAssertEqual(row.frame.height, themedHeight)
        XCTAssertTrue(row.isSelected)
    }

    @MainActor
    private func go(to url: URL, confirm: String, in app: XCUIApplication) throws {
        let button = app.buttons[confirm]
        XCTAssertTrue(button.waitForExistence(timeout: 6), app.debugDescription)
        app.typeKey("g", modifierFlags: [.command, .shift])
        let path = app.textFields["PathTextField"].firstMatch
        XCTAssertTrue(path.waitForExistence(timeout: 5), app.debugDescription)
        let board = NSPasteboard.general
        board.clearContents()
        defer { board.clearContents() }
        board.setString(url.path, forType: .string)
        path.typeKey("v", modifierFlags: .command)
        path.typeKey(.return, modifierFlags: [])
        button.click()
    }
}
