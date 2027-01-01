import XCTest

final class LocationTabUITests: XCTestCase {
    @MainActor
    func testLastLocationTabClosesWindowFromKeyboardAndMenus() {
        continueAfterFailure = false
        let app = launchFolio()
        let windows = app.windows.containing(.button, identifier: "newLocationTab")
        let window = windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let tab = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        )).firstMatch
        let title = "关闭当前标签页"
        for entry in ["快捷键", "文件菜单", "右键菜单", "命令中心"] {
            XCTAssertTrue(notes.waitForExistence(timeout: 5), "打开主窗口后才能验证\(entry)")
            notes.click()
            switch entry {
            case "快捷键":
                app.typeKey("w", modifierFlags: .command)
            case "文件菜单":
                app.menuBars.menuBarItems["File"].click()
                app.menuBars.menuItems[title].click()
            case "右键菜单":
                tab.rightClick()
                window.menuItems["关闭标签页"].click()
            default:
                app.typeKey("k", modifierFlags: .command)
                let panel = app.windows["commandCenter"]
                let query = panel.textFields["commandQuery"]
                XCTAssertTrue(query.waitForExistence(timeout: 4), "⌘K 应打开命令中心")
                app.typeText(">" + title)
                let closeTab = panel.buttons[title]
                XCTAssertTrue(closeTab.waitForExistence(timeout: 4), "命令中心应列出关闭当前标签页，\(panel.debugDescription)")
                closeTab.click()
            }
            XCTAssertTrue(window.waitForNonExistence(timeout: 5), entry)
            XCTAssertNotEqual(app.state, .notRunning)
            if entry != "命令中心" { app.typeKey("n", modifierFlags: .command) }
        }
    }

    @MainActor
    func testReopenBackgroundTabRestoresScrolledList() throws {
        try checkScrolledTab(filtered: false)
    }

    @MainActor
    func testReopenFilteredTabKeepsBothScrollPositions() throws {
        try checkScrolledTab(filtered: true)
    }

    @MainActor
    private func checkScrolledTab(filtered: Bool) throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for index in 1...60 {
            try Data().write(to: folder.appending(path: "File\(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let library = window.outlineRows.staticTexts["Library"]
        let first = window.outlineRows.staticTexts["File1.txt"]
        let last = window.outlineRows.staticTexts["File60.txt"]
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertTrue(library.waitForExistence(timeout: 7))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["重置窗口大小"].click()
        library.doubleClick()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let query = window.staticTexts["filterQuery"]
        if filtered {
            first.click()
            app.typeText("txt")
            XCTAssertTrue(query.waitForExistence(timeout: 4))
            XCTAssertEqual(query.value as? String, "txt")
        }
        first.scroll(byDeltaX: 0, deltaY: -2400)
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5), "滚动后未显示末行，\(window.debugDescription)")
        let position = last.frame.midY
        let original = tabs.firstMatch.identifier
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(library.waitForExistence(timeout: 5), "新标签页没有回到起始目录")
        window.buttons[original].rightClick()
        window.menuItems["关闭标签页"].click()
        XCTAssertTrue(window.buttons[original].waitForNonExistence(timeout: 4), "后台标签页未关闭")
        XCTAssertTrue(library.exists, "关闭后台页后当前目录变化")
        app.typeKey("t", modifierFlags: [.shift, .command])
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5), "恢复后末行不可见，\(window.debugDescription)")
        XCTAssertEqual(last.frame.midY, position, accuracy: 2)
        XCTAssertEqual(tabs.firstMatch.value as? String, "已选中")
        XCTAssertEqual(tabs.count, 2)
        if filtered {
            XCTAssertEqual(query.value as? String, "txt")
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(query.waitForNonExistence(timeout: 4))
            XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertTrue(window.outlineRows.firstMatch.isSelected)
        }
    }

    @MainActor
    func testReopenClosedTabRestoresFilterSelectionAndNavigation() {
        continueAfterFailure = false
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let cover = window.outlineRows.staticTexts["封面草稿.pdf"]
        let query = window.staticTexts["filterQuery"]
        let fileMenu = app.menuBars.menuBarItems["File"]
        let reopen = app.menuBars.menuItems["恢复关闭的标签页"]
        XCTAssertTrue(notes.waitForExistence(timeout: 6))
        app.typeKey("t", modifierFlags: .command)
        window.buttons["sidebar.cover"].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
        cover.click()
        app.typeText("pdf")
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(notes.waitForExistence(timeout: 3))

        window.buttons["editPath"].click()
        let editor = window.textFields["pathEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        app.typeKey("t", modifierFlags: [.shift, .command])
        XCTAssertTrue(editor.exists && notes.exists)
        window.buttons["cancelPath"].click()
        notes.click()
        app.typeKey("t", modifierFlags: [.shift, .command])
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
        XCTAssertEqual(query.value as? String, "pdf")
        XCTAssertTrue(window.outlineRows.firstMatch.isSelected)
        fileMenu.click()
        XCTAssertFalse(reopen.isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["goBack"].click()
        XCTAssertTrue(notes.waitForExistence(timeout: 3))
        window.buttons["goForward"].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(notes.waitForExistence(timeout: 3))
        fileMenu.click()
        XCTAssertTrue(reopen.isEnabled)
        reopen.click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
    }

    @MainActor
    func testSameNameTabsSwitchIndependentlyAndClosingPreservesActiveLocation() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let add = window.buttons["newLocationTab"]
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(tabs.count, 1)
        add.click()
        XCTAssertEqual(tabs.count, 2)
        let first = tabs.element(boundBy: 0)
        let second = tabs.element(boundBy: 1)
        XCTAssertNotEqual(first.identifier, second.identifier)
        XCTAssertEqual(first.label, second.label)
        XCTAssertEqual(second.value as? String, "已选中")
        let closeFirst = first.identifier.replacingOccurrences(of: "locationTab.", with: "locationTab.close.")
        let closeSecond = second.identifier.replacingOccurrences(of: "locationTab.", with: "locationTab.close.")
        captureWindow(window, named: "T015 同名标签页")

        window.buttons["sidebar.cover"].click()
        let cover = window.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        window.buttons["editPath"].click()
        let editor = window.textFields["pathEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3), window.debugDescription)
        app.typeText("draft")
        first.click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(window.buttons["breadcrumb.root"].waitForExistence(timeout: 3))
        XCTAssertTrue(window.staticTexts["Report.pdf"].exists)
        XCTAssertFalse(cover.exists)
        second.click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        captureWindow(window, named: "T015 切回封面")

        let originalFrame = first.frame
        XCTAssertFalse(window.buttons[closeFirst].exists)
        first.hover()
        XCTAssertTrue(window.buttons[closeFirst].waitForExistence(timeout: 3), "悬停第一个标签页后应出现关闭按钮")
        XCTAssertEqual(first.frame, originalFrame)
        window.buttons[closeFirst].click()
        XCTAssertEqual(tabs.count, 1)
        XCTAssertTrue(window.buttons[closeSecond].exists)
        XCTAssertTrue(add.exists)
        XCTAssertTrue(window.buttons["breadcrumb.cover"].exists)
        XCTAssertTrue(cover.exists)
        captureWindow(window, named: "T015 关闭非活动位置后保留标签行")

        add.click()
        XCTAssertTrue(window.buttons["breadcrumb.root"].waitForExistence(timeout: 3))
        let closeNew = tabs.element(boundBy: 1).identifier.replacingOccurrences(of: "locationTab.", with: "locationTab.close.")
        window.buttons[closeNew].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertEqual(tabs.count, 1)
        let last = tabs.firstMatch.identifier.replacingOccurrences(of: "locationTab.", with: "locationTab.close.")
        window.buttons[last].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
    }
}
