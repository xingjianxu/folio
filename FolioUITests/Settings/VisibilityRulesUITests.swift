import XCTest

final class VisibilityRulesUITests: XCTestCase {
    @MainActor
    func testInvalidRegexCorrectionGitignoreAndTemporaryReveal() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Keep", "Draft", "Notes.tmp"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        let ignore = fixture.directory.appending(path: ".gitignore")
        try Data("*.tmp".utf8).write(to: ignore)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.containing(.staticText, identifier: "browserSummary").firstMatch
        let rows = main.outlineRows.staticTexts
        XCTAssertTrue(rows["Draft"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(rows["Notes.tmp"].exists)
        app.typeKey(",", modifierFlags: .command)
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 5), app.debugDescription)
        window.selectSettingsPage("显示规则")
        window.checkBoxes["rules.respectGitignore"].click()
        XCTAssertTrue(rows["Notes.tmp"].waitForNonExistence(timeout: 5))
        let settings = fixture.data.appending(path: "settings.json")
        let before = try Data(contentsOf: settings)
        window.buttons["rules.visibility"].click()
        let add = app.buttons["添加规则"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), window.debugDescription)
        add.click()
        app.popUpButtons["visibility-kind"].click()
        app.menuItems["正则表达式"].click()
        let pattern = app.textFields["visibility-pattern"]
        pattern.click()
        pattern.typeText("[")
        let save = app.buttons["保存"]
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(try Data(contentsOf: settings), before)
        captureWindow(window, named: "T246 非法正则保留草稿")
        pattern.typeKey("a", modifierFlags: .command)
        pattern.typeText("^Draft")
        XCTAssertTrue(save.isEnabled)
        captureWindow(window, named: "T246 更正正则")
        save.click()
        XCTAssertTrue(rows["Draft"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(rows["Keep"].exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        let summary = main.staticTexts["browserSummary"]
        XCTAssertTrue((summary.value as? String)?.contains("可见 1 项，已隐藏 3 项") == true, main.debugDescription)
        captureWindow(main, named: "T246 同时隐藏系统项、自定义规则和 gitignore 匹配项")
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(rows["Draft"].waitForExistence(timeout: 5))
        XCTAssertTrue(rows["Notes.tmp"].exists)
        XCTAssertTrue(rows[".gitignore"].exists)
        XCTAssertTrue((summary.value as? String)?.contains("共 4 项，含 3 个隐藏项") == true)
        captureWindow(main, named: "T246 全部显示")
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(rows["Draft"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(rows["Notes.tmp"].exists)
        XCTAssertTrue((summary.value as? String)?.contains("可见 1 项，已隐藏 3 项") == true)
        try Data("!*.tmp".utf8).write(to: ignore)
        XCTAssertTrue(rows["Notes.tmp"].waitForExistence(timeout: 8), main.debugDescription)
        XCTAssertTrue((summary.value as? String)?.contains("可见 2 项，已隐藏 2 项") == true)
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Draft")), Data("Draft".utf8))
        captureWindow(main, named: "T246 恢复隐藏并更新 gitignore")
    }
}

extension VisibilityRulesUITests {
    @MainActor
    func testWorkspaceInheritsGlobalAndSubdirectoryOverridesBoth() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let subdirectory = fixture.directory.appending(path: "Album")
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false)
        for folder in [fixture.directory, subdirectory] {
            for name in ["Global", "Studio", "Local"] {
                try Data(name.utf8).write(to: folder.appending(path: name))
            }
        }
        try fixture.start()
        let spaces = ["Home", "Work"].map {
            ["id": UUID().uuidString, "name": $0, "color": "blue", "icon": "folder", "favoriteScope": "combined"]
        }
        let windows: [String: Any] = ["version": 3, "spaces": spaces, "windows": []]
        try JSONSerialization.data(withJSONObject: windows).write(to: fixture.data.appending(path: "windows.json"))
        func layer(_ scope: String, _ target: String, _ pattern: String, replace: Bool = false) -> [String: Any] {
            ["scope": scope, "target": target, "replace": replace,
             "rules": [["kind": "name", "pattern": pattern, "enabled": true]]]
        }
        let layers = [
            layer("global", "", "Global"),
            layer("space", try XCTUnwrap(spaces.last?["id"]), "Studio"),
            layer("directory", subdirectory.path, "Local", replace: true)
        ]
        let settings: [String: Any] = ["version": 1, "values": ["rules.visibility": layers]]
        try JSONSerialization.data(withJSONObject: settings).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Studio"].waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertFalse(rows["Global"].exists)
        let menu = window.descendants(matching: .any)["sidebarWorkspace"]
        menu.click()
        menu.menuItems["Work"].click()
        XCTAssertTrue(rows["Local"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(rows["Global"].exists)
        XCTAssertFalse(rows["Studio"].exists)
        captureWindow(window, named: "T246 空间继承全局隐藏规则")
        rows["Album"].doubleClick()
        XCTAssertTrue(rows["Global"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(rows["Studio"].exists)
        XCTAssertFalse(rows["Local"].exists)
        captureWindow(window, named: "T246 目录覆盖两级规则")
    }
}
