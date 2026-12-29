import XCTest

@MainActor
final class ContextMenuSettingsUITests: XCTestCase {
    func testEditIndependentMenusAndUseNestedCommandOnAnUnselectedRow() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try FileManager.default.createDirectory(at: fixture.directory.appending(path: "Folder"),
                                                withIntermediateDirectories: false)
        try Data().write(to: fixture.directory.appending(path: "Note.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let browser = app.windows.firstMatch
        XCTAssertTrue(browser.outlineRows.staticTexts["Note.txt"].waitForExistence(timeout: 8))
        app.typeKey(",", modifierFlags: .command)
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        window.selectSettingsPage("右键菜单")
        window.buttons["menus.contextMenus"].click()
        let editor = app.sheets.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        func choose(_ id: String, _ value: String) {
            editor.popUpButtons[id].click()
            app.menuItems[value].click()
        }
        choose("menu-display-openWith", "隐藏")
        choose("menu-group-rename", "整理")
        editor.buttons["menu-up-preview"].click()
        editor.checkBoxes["系统服务"].click()
        captureWindow(window, named: "T250 文件菜单的顺序、隐藏、子菜单与服务")
        choose("menu-scope", "文件夹")
        choose("menu-display-openWith", "隐藏")
        choose("menu-group-open", "导航")
        choose("menu-scope", "空白处")
        choose("menu-display-newFile", "隐藏")
        choose("menu-display-back", "仅可用时显示")
        choose("menu-group-newFolder", "整理")
        captureWindow(window, named: "T250 空白处条件显示")
        editor.buttons["保存"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        XCTAssertTrue(window.buttons["reset-menus.contextMenus"].waitForExistence(timeout: 4))
        window.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.waitForNonExistence(timeout: 4))

        let folder = browser.outlineRows.staticTexts["Folder"]
        let file = browser.outlineRows.staticTexts["Note.txt"]
        folder.click()
        file.rightClick()
        XCTAssertTrue(browser.menuItems["整理"].waitForExistence(timeout: 4), browser.debugDescription)
        XCTAssertFalse(browser.menuItems["打开方式"].exists)
        browser.menuItems["整理"].hover()
        let rename = browser.menuItems["重命名…"]
        XCTAssertTrue(rename.waitForExistence(timeout: 4), browser.debugDescription)
        captureWindow(browser, named: "T250 文件子菜单")
        rename.click()
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertEqual(field.value as? String, "Note.txt")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        file.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            .withOffset(.init(dx: 0, dy: 85)).rightClick()
        XCTAssertTrue(browser.menuItems["整理"].waitForExistence(timeout: 4))
        XCTAssertFalse(browser.menuItems["新建文件…"].exists)
        XCTAssertFalse(browser.menuItems["后退"].exists)
        captureWindow(browser, named: "T250 空白处自定义菜单")
        app.typeKey(.escape, modifierFlags: [])
        folder.rightClick()
        XCTAssertTrue(browser.menuItems["导航"].waitForExistence(timeout: 4))
        XCTAssertFalse(browser.menuItems["打开方式"].exists)
        browser.menuItems["导航"].hover()
        let open = browser.menuItems["打开文件夹"]
        XCTAssertTrue(open.waitForExistence(timeout: 4))
        captureWindow(browser, named: "T250 文件夹子菜单")
        open.click()
        XCTAssertTrue(browser.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
    }
}
