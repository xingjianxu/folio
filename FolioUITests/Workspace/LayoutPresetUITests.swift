import XCTest

@MainActor
final class LayoutPresetUITests: XCTestCase {
    private func choose(_ item: String, in app: XCUIApplication) {
        app.windows.firstMatch.toolbars.descendants(matching: .any)["viewOptions"].firstMatch.click()
        app.menuItems["布局预设"].hover()
        let action = app.menuItems[item]
        XCTAssertTrue(action.waitForExistence(timeout: 4), app.debugDescription)
        // At the screen edge macOS opens this submenu to the left. Wait
        // until the pointer has crossed into the submenu before selecting.
        action.hover()
        action.click()
        XCTAssertTrue(action.waitForNonExistence(timeout: 3), app.debugDescription)
    }

    func testPresetRejectsLocationFromAnotherLibrary() throws {
        continueAfterFailure = false
        let first = try LiveBrowserFixture()
        defer { first.cleanUp() }
        let second = try LiveBrowserFixture()
        defer { second.cleanUp() }
        try Data().write(to: first.directory.appending(path: "Original.txt"))
        try Data().write(to: second.directory.appending(path: "Other.txt"))
        try first.start()
        let app = first.launch()
        XCTAssertTrue(app.windows.firstMatch.outlineRows.staticTexts["Original.txt"].waitForExistence(timeout: 8))
        choose("保存当前布局…", in: app)
        let field = app.textFields["layoutPresetName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.click()
        app.typeText("Local")
        app.checkBoxes["layoutPresetLocations"].click()
        app.buttons["saveLayoutPreset"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        app.terminate()

        try second.start()
        try FileManager.default.copyItem(at: first.data.appending(path: "layouts.json"),
                                         to: second.data.appending(path: "layouts.json"))
        let other = second.launch()
        defer { other.terminate() }
        let window = other.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Other.txt"].waitForExistence(timeout: 8))
        choose("Local · 含目录", in: other)
        let back = window.buttons["returnToStart"]
        XCTAssertTrue(back.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.staticTexts["位置不可用"].exists)
        XCTAssertFalse(rows["Original.txt"].exists || rows["Other.txt"].exists)
        captureWindow(window, named: "T117 原目录仍在，另一资料库拒绝原引用")
        back.click()
        XCTAssertTrue(rows["Other.txt"].waitForExistence(timeout: 6))
    }

    func testSaveApplyAcrossSpacesAndRejectMissingLocationAfterRestart() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        for name in ["Design", "Music", "Photos"] {
            let child = fixture.directory.appending(path: name)
            try files.createDirectory(at: child, withIntermediateDirectories: false)
            try Data().write(to: child.appending(path: name + ".txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let space = window.descendants(matching: .any)["sidebarWorkspace"]

        func enter(_ folder: String) {
            XCTAssertTrue(rows[folder].waitForExistence(timeout: 8), window.debugDescription)
            rows[folder].doubleClick()
            XCTAssertTrue(rows[folder + ".txt"].waitForExistence(timeout: 6))
        }

        func save(_ name: String, includingLocations: Bool) {
            choose("保存当前布局…", in: app)
            let field = app.textFields["layoutPresetName"]
            XCTAssertTrue(field.waitForExistence(timeout: 4), app.debugDescription)
            field.click()
            app.typeText(name)
            if includingLocations {
                app.checkBoxes["layoutPresetTabs"].click()
                app.checkBoxes["layoutPresetLocations"].click()
                captureWindow(window, named: "T117 选取标签页和目录")
            }
            app.buttons["saveLayoutPreset"].click()
            XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        }

        enter("Design")
        choose("双栏", in: app)
        enter("Music")
        save("Columns", includingLocations: false)
        save("Library", includingLocations: true)
        createSpace("Studio", in: app)
        enter("Photos")
        choose("Columns", in: app)
        XCTAssertTrue(rows["Design"].waitForExistence(timeout: 6))
        XCTAssertTrue(rows["Photos.txt"].exists)
        XCTAssertFalse(rows["Design.txt"].exists)
        XCTAssertFalse(rows["Music.txt"].exists)
        captureWindow(window, named: "T117 跨空间仅应用分栏，保留 Photos")
        choose("Library · 含标签和目录", in: app)
        XCTAssertTrue(rows["Design.txt"].waitForExistence(timeout: 6))
        XCTAssertTrue(rows["Music.txt"].waitForExistence(timeout: 6))
        XCTAssertEqual(space.value as? String, "Studio")
        captureWindow(window, named: "T117 原空间不变，恢复指定的两个目录")

        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
        try files.moveItem(at: fixture.directory.appending(path: "Design"),
                           to: fixture.root.appending(path: "Moved"))
        app.launch()
        XCTAssertTrue(rows["Music.txt"].waitForExistence(timeout: 8))
        choose("单栏", in: app)
        XCTAssertFalse(window.staticTexts["位置不可用"].exists)
        choose("Library · 含标签和目录", in: app)
        let back = window.buttons["returnToStart"]
        XCTAssertTrue(back.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertTrue(window.staticTexts["位置不可用"].exists)
        XCTAssertTrue(rows["Music.txt"].waitForExistence(timeout: 6))
        XCTAssertFalse(rows["Photos"].exists)
        captureWindow(window, named: "T117 重启后重新应用，缺失目录不可用")
        back.click()
        XCTAssertTrue(rows["Photos"].waitForExistence(timeout: 6))
    }
}
