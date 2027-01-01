import XCTest

final class CommandCenterUITests: XCTestCase {
    @MainActor
    func testSwitchingWindowsCancelsPanelAndPreservesNewKeyboardTarget() throws {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let browsers = app.windows.containing(.button, identifier: "toggleSplitPane")
        XCTAssertTrue(browsers.firstMatch.waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(browsers.element(boundBy: 1).waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems["搜索文件或命令…"].click()
        let panel = app.windows["commandCenter"]
        XCTAssertTrue(panel.waitForExistence(timeout: 3), app.debugDescription)
        let right = try XCTUnwrap(browsers.allElementsBoundByIndex.max { $0.frame.midX < $1.frame.midX })
        right.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.85)).click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        app.typeKey("p", modifierFlags: [.command, .shift])
        let sort = panel.buttons["反转名称排序"]
        XCTAssertTrue(sort.waitForExistence(timeout: 3), app.debugDescription)
        sort.click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        let windows = browsers.allElementsBoundByIndex.sorted { $0.frame.midX < $1.frame.midX }
        XCTAssertEqual(windows.count, 2)
        XCTAssertLessThan(windows[0].staticTexts["Notes.md"].frame.midY, windows[0].staticTexts["Report.pdf"].frame.midY)
        XCTAssertGreaterThan(windows[1].staticTexts["Notes.md"].frame.midY, windows[1].staticTexts["Report.pdf"].frame.midY)
    }

    @MainActor
    func testFloatingCenterPrefixesClearAndOutsideClick() {
        let app = launchFolio()
        let browser = app.windows.containing(.button, identifier: "toggleSplitPane").firstMatch
        let row = browser.outlineRows.containing(.staticText, identifier: "Photo 2.jpg").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        app.typeKey("p", modifierFlags: [.command, .shift])
        let panel = app.windows["commandCenter"]
        let query = panel.textFields["commandQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(panel.staticTexts["可用命令"].exists, panel.debugDescription)
        let frame = panel.frame
        XCTAssertEqual(frame.width, 660, accuracy: 1)
        XCTAssertTrue(panel.buttons["反转名称排序"].isSelected, panel.debugDescription)
        captureWindow(panel, named: "命令中心初始状态")
        panel.buttons["commandPrefix.#"].click()
        XCTAssertEqual(query.value as? String, "#")
        app.typeText("delivery")
        XCTAssertTrue(panel.buttons["#项目/交付"].waitForExistence(timeout: 3), "标签匹配 \(panel.debugDescription)")
        XCTAssertEqual(panel.frame.minY, frame.minY, accuracy: 1)
        XCTAssertLessThan(panel.frame.height, frame.height)
        panel.buttons["clearCommandQuery"].click()
        XCTAssertTrue(panel.buttons["commandPrefix.>"].waitForExistence(timeout: 3), "清空搜索 \(panel.debugDescription)")
        XCTAssertEqual(panel.frame, frame)
        app.typeText("photo")
        let photo = panel.buttons["Photo 2.jpg"]
        XCTAssertTrue(photo.waitForExistence(timeout: 3), panel.debugDescription)
        XCTAssertTrue(photo.isSelected, panel.debugDescription)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(panel.buttons["Photo 10.jpg"].isSelected, panel.debugDescription)
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(photo.isSelected, panel.debugDescription)
        // Use blank file-list space outside the small panel, away from sidebar navigation.
        browser.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: 0.85)).click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(row.exists)
        XCTAssertFalse(row.isSelected)
    }

    @MainActor
    func testMixedResultsNavigateAcrossGroupsAndClickSelectsFile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = "版本历史.md"
        try Data().write(to: fixture.directory.appending(path: file))
        try fixture.start()
        try Data(#"{"version":1,"values":{"appearance.mode":"dark"}}"#.utf8)
            .write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch()
        defer { app.terminate() }
        let browser = app.windows.containing(.staticText, identifier: file).firstMatch
        XCTAssertTrue(browser.waitForExistence(timeout: 7))
        app.typeKey("p", modifierFlags: [.command, .shift])
        let panel = app.windows["commandCenter"]
        let query = panel.textFields["commandQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(panel.buttons["commandPrefix.#"].exists)
        app.typeText("历史")
        let match = panel.buttons[file]
        let action = panel.buttons["操作历史"]
        let search = panel.buttons["完整搜索「历史」"]
        XCTAssertTrue(search.waitForExistence(timeout: 3), panel.debugDescription)
        XCTAssertTrue(panel.staticTexts["当前列表"].exists)
        XCTAssertTrue(panel.staticTexts["命令"].exists)
        XCTAssertTrue(match.isSelected)
        XCTAssertLessThan(match.frame.midY, action.frame.midY)
        XCTAssertLessThan(action.frame.midY, search.frame.midY)
        captureWindow(panel, named: "命令中心文件、命令和完整搜索分组")
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(action.isSelected)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(search.isSelected)
        match.click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 3))
        XCTAssertTrue(browser.outlineRows.containing(.staticText, identifier: file).firstMatch.isSelected)
        XCTAssertFalse(app.textFields["fullSearchQuery"].exists)
    }

    @MainActor
    func testShortcutAndMenuSortOnlyActivePaneAndEscapeRestoresListInput() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let split = window.toolbars.buttons["toggleSplitPane"]
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        split.click()
        func rows(_ name: String) -> [XCUIElement] {
            window.staticTexts.matching(identifier: name).allElementsBoundByIndex.sorted {
                $0.frame.minX < $1.frame.minX
            }
        }
        let notes = rows("Notes.md")
        XCTAssertEqual(notes.count, 2)
        notes[1].click()
        let field = app.textFields["commandQuery"]
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(field.waitForExistence(timeout: 3), app.debugDescription)
        app.typeText(">")
        XCTAssertTrue(app.buttons["反转名称排序"].waitForExistence(timeout: 2), app.debugDescription)
        captureWindow(window, named: "T026 右栏内置命令")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertLessThan(rows("Notes.md")[0].frame.midY, rows("Report.pdf")[0].frame.midY)
        XCTAssertGreaterThan(rows("Notes.md")[1].frame.midY, rows("Report.pdf")[1].frame.midY)
        captureWindow(window, named: "T026 仅右栏降序")
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["反转名称排序"].click()
        XCTAssertLessThan(rows("Notes.md")[1].frame.midY, rows("Report.pdf")[1].frame.midY)

        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        app.typeText(">unknown")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["noCommandResults"].waitForExistence(timeout: 2))
        XCTAssertFalse(window.staticTexts["filterQuery"].exists)
        captureWindow(window, named: "T026 无匹配时回车保留输入")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        app.typeText("pho")
        let filter = window.staticTexts["filterQuery"]
        XCTAssertTrue(filter.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(filter.value as? String, "pho")
        XCTAssertGreaterThan(filter.frame.midX, rows("Photo 2.jpg")[0].frame.midX)
        XCTAssertEqual(rows("Notes.md").count, 1)
        captureWindow(window, named: "T026 Esc 后直接输入仅过滤右栏")
    }

    @MainActor
    func testArrowKeysAndReturnNavigateUsingCurrentHistory() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let cover = window.buttons["sidebar.cover"]
        XCTAssertTrue(cover.waitForExistence(timeout: 5))
        cover.click()
        let field = app.textFields["commandQuery"]
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.staticTexts["封面草稿.pdf"].exists)
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["Notes.md"].waitForExistence(timeout: 3))
        XCTAssertTrue(window.buttons["goForward"].isEnabled)
        XCTAssertGreaterThan(window.staticTexts["Notes.md"].frame.midY, window.staticTexts["Report.pdf"].frame.midY)
        captureWindow(window, named: "T026 排序后通过命令历史后退")
    }
}
