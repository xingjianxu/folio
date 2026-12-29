import XCTest

final class TaskTabUITests: XCTestCase {
    @MainActor
    func testToolbarSwitchesBetweenCollapsedTasksAndRestoresTheTabBar() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["720 pt"].click()
        let menu = window.toolbars.descendants(matching: .any)["taskSwitcher"].firstMatch
        let tabs = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'taskTab.'"))
        let add = window.buttons["newTaskTab"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(menu.exists)
        // After restoring a very narrow window the sample tree may still be collapsed.
        // Use its root, which is available independently of child expansion.
        let sidebar = window.buttons["sidebar.projects"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 4), window.debugDescription)
        sidebar.click()
        let album = window.outlineRows.staticTexts["画册"]
        XCTAssertTrue(album.waitForExistence(timeout: 3), window.debugDescription)
        let initial = album.frame.midY
        add.click()
        XCTAssertTrue(menu.waitForExistence(timeout: 3), window.toolbars.debugDescription)
        XCTAssertTrue(add.isHittable)
        XCTAssertEqual(tabs.count, 0)
        XCTAssertTrue(window.outlineRows.staticTexts["Report.pdf"].exists)
        menu.click()
        app.menuItems.matching(NSPredicate(format: "identifier BEGINSWITH 'taskChoice.'")).firstMatch.click()
        XCTAssertTrue(album.waitForExistence(timeout: 3))
        XCTAssertEqual(tabs.count, 0)
        XCTAssertEqual(album.frame.midY, initial, accuracy: 2)
        expandTaskTabs(in: window)
        XCTAssertGreaterThan(album.frame.midY, initial + 20)
        menu.click()
        app.menuItems["收起任务标签栏"].click()
        XCTAssertTrue(tabs.firstMatch.waitForNonExistence(timeout: 3))

        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        defer { resizeWindow(window, toWidth: 720) }
        for width in [900, 520] {
            resizeWindow(window, toWidth: width)
            XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 3),
                          "任务菜单 \(width) pt \(window.toolbars.firstMatch.debugDescription)")
            XCTAssertFalse(window.buttons["commandSearch"].exists)
            XCTAssertTrue(window.buttons["editPath"].wait(for: \.isHittable, toEqual: true, timeout: 3),
                          window.toolbars.firstMatch.debugDescription)
            if width == 520 {
                XCTAssertTrue(window.buttons["floatingSidebar"].isHittable, window.toolbars.firstMatch.debugDescription)
            }
            app.typeKey("k", modifierFlags: .command)
            let query = app.textFields["commandQuery"]
            XCTAssertTrue(query.waitForExistence(timeout: 4))
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(query.waitForNonExistence(timeout: 3))
        }
        menu.click()
        XCTAssertTrue(window.menuItems["新建任务标签"].isEnabled, window.menuItems.debugDescription)
        window.menuItems["关闭当前任务标签"].click()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.outlineRows.staticTexts["Report.pdf"].exists)
    }

    @MainActor
    func testSwitchingAndClosingTasksRestoresPanelAndInspector() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let add = window.buttons["newTaskTab"]
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'taskTab.' AND NOT identifier BEGINSWITH 'taskTab.close.'"
        ))
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(tabs.count, 0)
        reverseNameSort(in: app)
        let inspector = window.staticTexts["windowInspectorTitle"]
        window.buttons["toggleInspector"].click()
        XCTAssertTrue(inspector.waitForExistence(timeout: 3))

        add.click()
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 3))
        expandTaskTabs(in: window)
        XCTAssertEqual(tabs.count, 2)
        let first = tabs.element(boundBy: 0)
        let second = tabs.element(boundBy: 1)
        XCTAssertNotEqual(first.identifier, second.identifier)
        window.buttons["sidebar.cover"].click()
        let cover = window.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        captureWindow(window, named: "T013 切换第二任务到封面")

        first.click()
        XCTAssertTrue(window.buttons["breadcrumb.root"].waitForExistence(timeout: 3))
        XCTAssertTrue(inspector.waitForExistence(timeout: 3))
        let notes = window.staticTexts["Notes.md"]
        let report = window.staticTexts["Report.pdf"]
        XCTAssertGreaterThan(notes.frame.midY, report.frame.midY)
        captureWindow(window, named: "T013 第一任务恢复检查器和降序")
        second.click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 3))
        let closeID = second.identifier.replacingOccurrences(of: "taskTab.", with: "taskTab.close.")
        window.buttons[closeID].click()
        XCTAssertTrue(inspector.waitForExistence(timeout: 3))
        XCTAssertEqual(tabs.count, 0)
        XCTAssertTrue(add.exists)
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["反转名称排序"].click()
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)
        captureWindow(window, named: "T013 关闭后菜单作用于剩余任务")
    }
}
