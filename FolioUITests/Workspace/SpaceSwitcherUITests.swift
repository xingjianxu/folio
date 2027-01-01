import XCTest

@MainActor
final class SpaceSwitcherUITests: XCTestCase {
    func testSpecificSpaceAndInteractiveChoiceCanCoexist() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Sample.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Sample.txt"].waitForExistence(timeout: 7))
        createSpace("Studio", in: app)
        app.typeKey(",", modifierFlags: .command)
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.selectSettingsPage("快捷键")
        for key in ["j", "b"] {
            let search = settings.textFields["shortcut-search"]
            search.click()
            search.typeText("window.space")
            let bind = settings.buttons["bind-window.space"]
            XCTAssertTrue(bind.waitForExistence(timeout: 4))
            bind.click()
            if key == "j" {
                app.popUpButtons["shortcut-target"].click()
                app.menuItems["Studio"].firstMatch.click()
            }
            let input = app.textFields["shortcut-keys"]
            input.click()
            input.typeText("ctrl+cmd+" + key)
            app.buttons["apply-shortcut"].click()
            XCTAssertTrue(input.waitForNonExistence(timeout: 5))
        }
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        let menu = window.workspaceSwitcher
        app.typeKey("b", modifierFlags: [.control, .command])
        let choose = app.sheets.buttons["默认空间"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 4))
        choose.click()
        XCTAssertTrue(choose.waitForNonExistence(timeout: 4))
        XCTAssertEqual(menu.value as? String, "默认空间")
        app.typeKey("j", modifierFlags: [.control, .command])
        XCTAssertEqual(menu.value as? String, "Studio")
    }

    func testSpaceShortcutAndDeletePreserveSwitcherVisibility() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Sample.txt")
        try Data("sample".utf8).write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Sample.txt"].waitForExistence(timeout: 7))
        createSpace("Studio", in: app, shortcut: "⌃⌘3")
        let menu = window.workspaceSwitcher
        menu.click()
        menu.menuItems["默认空间"].click()
        XCTAssertEqual(menu.value as? String, "默认空间")
        app.typeKey("3", modifierFlags: [.control, .command])
        XCTAssertEqual(menu.value as? String, "Studio")
        menu.click()
        menu.menuItems["编辑当前空间…"].click()
        XCTAssertTrue(app.textFields["spaceName"].waitForExistence(timeout: 5))
        captureWindow(window, named: "T111 共享的空间设置")
        app.buttons["删除空间…"].click()
        app.buttons["删除"].click()
        XCTAssertTrue(app.textFields["spaceName"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(menu.value as? String, "默认空间")
        XCTAssertTrue(window.outlineRows.staticTexts["Sample.txt"].waitForExistence(timeout: 7))
        XCTAssertEqual(try Data(contentsOf: file), Data("sample".utf8))
        captureWindow(window, named: "T111 删除后仅余默认空间，切换器仍然显示")
    }

    func testTwoWindowsShareSpaceNameButKeepIndependentSorting() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let windows = app.windows.containing(.button, identifier: "toggleSplitPane")
        let front = windows.element(boundBy: 0)
        XCTAssertTrue(front.outlineRows.staticTexts["A.txt"].waitForExistence(timeout: 7))
        createSpace("Studio", in: app)
        XCTAssertTrue(front.outlineRows.staticTexts["A.txt"].waitForExistence(timeout: 7))
        reverseNameSort(in: app)
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        let back = windows.element(boundBy: 1)
        XCTAssertTrue(back.waitForExistence(timeout: 7))
        XCTAssertTrue(front.outlineRows.staticTexts["A.txt"].waitForExistence(timeout: 7))
        let switcher = front.workspaceSwitcher
        switcher.click()
        switcher.menuItems["Studio"].click()
        XCTAssertTrue(front.outlineRows.staticTexts["A.txt"].waitForExistence(timeout: 7))
        switcher.click()
        switcher.menuItems["编辑当前空间…"].click()
        let field = app.textFields["spaceName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Shared")
        app.buttons["saveSpace"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        for window in [front, back] {
            let picker = window.workspaceSwitcher
            XCTAssertEqual(picker.value as? String, "Shared", window.debugDescription)
        }
        XCTAssertLessThan(front.outlineRows.staticTexts["A.txt"].frame.midY,
                          front.outlineRows.staticTexts["B.txt"].frame.midY)
        XCTAssertGreaterThan(back.outlineRows.staticTexts["A.txt"].frame.midY,
                             back.outlineRows.staticTexts["B.txt"].frame.midY)
        captureWindow(front, named: "T111 共享名称，第二窗升序")
        captureWindow(back, named: "T111 共享名称，第一窗仍降序")
    }

    func testToolbarSwitchesSpacesAlongsideCommandAndPathAtBothWidths() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let a = window.outlineRows.staticTexts["A.txt"]
        let b = window.outlineRows.staticTexts["B.txt"]
        let menu = window.workspaceSwitcher
        XCTAssertTrue(a.waitForExistence(timeout: 7))
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertFalse(window.descendants(matching: .any)["sidebarWorkspace"].exists)
        XCTAssertEqual(menu.value as? String, "默认空间")
        // A previous window may have left the system split view collapsed.
        let sidebarVisible = a.frame.minX > window.frame.minX + 100
        if sidebarVisible { app.typeKey("s", modifierFlags: [.option, .command]) }
        expectation(for: NSPredicate { _, _ in a.frame.minX < window.frame.minX + 100 }, evaluatedWith: window)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(menu.isHittable, window.toolbars.debugDescription)
        reverseNameSort(in: app)
        XCTAssertGreaterThan(a.frame.midY, b.frame.midY)
        menu.click()
        XCTAssertFalse(menu.menuItems["在侧栏显示空间切换器"].exists)
        menu.menuItems["新建工作空间…"].click()
        saveNewSpace("Studio", in: app)
        XCTAssertEqual(menu.value as? String, "Studio")
        XCTAssertTrue(a.waitForExistence(timeout: 7))
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        captureWindow(window, named: "T111 新空间默认排序")
        menu.click()
        menu.menuItems["默认空间"].click()
        XCTAssertTrue(a.waitForExistence(timeout: 7))
        XCTAssertGreaterThan(a.frame.midY, b.frame.midY)
        captureWindow(window, named: "标题栏回到原空间降序")
        if sidebarVisible { app.typeKey("s", modifierFlags: [.option, .command]) }

        app.typeKey("p", modifierFlags: [.command, .shift])
        let query = app.textFields["commandQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        app.typeText("@zzz")
        XCTAssertTrue(app.staticTexts["noCommandResults"].waitForExistence(timeout: 3))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(query.exists)
        app.typeKey("a", modifierFlags: .command)
        app.typeText("@stu")
        XCTAssertTrue(app.buttons["Studio"].waitForExistence(timeout: 3))
        captureWindow(window, named: "T111 命令中心按名称筛选空间")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(query.waitForNonExistence(timeout: 3))
        XCTAssertTrue(a.waitForExistence(timeout: 7))
        XCTAssertLessThan(a.frame.midY, b.frame.midY)

        resizeWindow(window, toWidth: 520)
        defer { resizeWindow(window, toWidth: 720) }
        XCTAssertEqual(menu.value as? String, "Studio")
        XCTAssertTrue(menu.isHittable, window.toolbars.debugDescription)
        menu.click()
        menu.menuItems["默认空间"].click()
        XCTAssertEqual(menu.value as? String, "默认空间")
        XCTAssertTrue(a.waitForExistence(timeout: 7))
        XCTAssertGreaterThan(a.frame.midY, b.frame.midY)
        window.buttons["editPath"].click()
        let field = window.textFields["pathEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("@Studio")
        XCTAssertTrue(window.buttons["Studio"].waitForExistence(timeout: 3))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertTrue(a.waitForExistence(timeout: 7))
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        XCTAssertEqual(menu.value as? String, "Studio")
        captureWindow(window, named: "T111 窄窗口地址栏切换空间后恢复升序")
    }
}

extension SpaceSwitcherUITests {
    func testOrganizeWorkspaceAndRestoreInspectorAndTabs() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Sample.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Sample.txt"].waitForExistence(timeout: 7))
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }
        let menu = window.workspaceSwitcher
        let add = window.buttons["newLocationTab"]
        XCTAssertEqual(add.label, "新建标签页")
        add.click()
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertEqual(tabs.count, 2)
        window.buttons["toggleInspector"].click()
        let inspector = window.staticTexts["windowInspectorTitle"]
        XCTAssertTrue(inspector.waitForExistence(timeout: 4))
        createSpace("Studio", in: app)
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 4))
        XCTAssertEqual(tabs.count, 1)
        func organize(_ title: String) {
            menu.click()
            app.menuItems["整理当前空间"].firstMatch.hover()
            app.menuItems[title].firstMatch.click()
        }
        organize("固定工作空间")
        organize("新建工作空间组…")
        let field = app.textFields["组名"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.click()
        app.typeText("Art")
        app.buttons["创建"].firstMatch.click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        menu.click()
        XCTAssertTrue(menu.menuItems["Art · Studio"].exists)
        menu.menuItems["默认空间"].click()
        XCTAssertTrue(inspector.waitForExistence(timeout: 4))
        XCTAssertEqual(tabs.count, 2)
        menu.click()
        menu.menuItems["Art · Studio"].click()
        organize("移出工作空间组")
        organize("取消固定工作空间")
        returnToDefaultSpace(in: window)
        XCTAssertEqual(tabs.count, 2)
    }
}
