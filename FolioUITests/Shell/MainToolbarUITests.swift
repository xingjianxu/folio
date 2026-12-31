import XCTest

final class MainToolbarUITests: XCTestCase {
    @MainActor
    func testWorkspaceButtonFollowsInspectorAtAllWidths() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        let menu = window.workspaceSwitcher
        XCTAssertTrue(menu.waitForExistence(timeout: 7), toolbar.debugDescription)
        defer { resizeWindow(window, toWidth: 720) }
        for width in [900, 720, 640, 520] {
            resizeWindow(window, toWidth: width)
            XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 3), toolbar.debugDescription)
            let inspector = toolbar.buttons["toggleInspector"]
            XCTAssertLessThanOrEqual(menu.frame.maxX, toolbar.frame.maxX, toolbar.debugDescription)
            XCTAssertTrue(inspector.isHittable, "检查器 " + toolbar.debugDescription)
            XCTAssertLessThanOrEqual(inspector.frame.maxX, menu.frame.minX + 1, toolbar.debugDescription)
            XCTAssertTrue(window.buttons["editPath"].wait(for: \.isHittable, toEqual: true, timeout: 3),
                          "地址编辑按钮 \(width) pt " + window.buttons["editPath"].debugDescription)
            XCTAssertFalse(toolbar.descendants(matching: .any)["taskSwitcher"].exists)
            XCTAssertFalse(window.buttons["newTaskTab"].exists)
            XCTAssertEqual(menu.value as? String, "默认空间")
            menu.click()
            XCTAssertTrue(menu.menuItems["默认空间"].waitForExistence(timeout: 2),
                          "空间菜单 \(width) pt " + menu.debugDescription)
            app.typeKey(.escape, modifierFlags: [])
        }
    }

    @MainActor
    func testTitleBarDragsWindowBetweenSidebarAndViewMenu() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let bar = window.toolbars.firstMatch
        XCTAssertTrue(bar.descendants(matching: .any)["viewOptions"].waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        let origin = window.frame.origin
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 96, dy: 52)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertGreaterThan(window.frame.minX, origin.x + 70)
        XCTAssertGreaterThan(window.frame.minY, origin.y + 30)
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
    }

    @MainActor
    func testQuickLookFromViewMenuAtBothWindowWidthsAndInspectorClosePreservesSelection() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }
        let eye = window.toolbars.buttons["toolbarQuickLook"]
        let view = window.toolbars.descendants(matching: .any)["viewOptions"]
        notes.click()
        let preview = app.staticTexts["previewTitle"]
        func verifyPreview() {
            XCTAssertFalse(eye.exists)
            view.click()
            window.menuItems["快速查看"].click()
            XCTAssertTrue(preview.waitForExistence(timeout: 4))
            XCTAssertEqual(preview.value as? String, "Notes.md")
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(preview.waitForNonExistence(timeout: 4))
        }

        verifyPreview()
        window.toolbars.buttons["toggleInspector"].click()
        let close = window.buttons["closeInspector"]
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        close.click()
        XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Notes.md").firstMatch.isSelected)
        resizeWindow(window, toWidth: 720)
        verifyPreview()
    }

    @MainActor
    func testCompactTitleBarAndPaneNavigationFitWindowWidths() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        let edit = window.buttons["editPath"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), toolbar.debugDescription)
        defer { resizeWindow(window, toWidth: 720) }
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        for width in [900, 720, 640, 520] {
            resizeWindow(window, toWidth: width)
            XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 3), toolbar.debugDescription)
            XCTAssertFalse(window.buttons["commandSearch"].exists)
            XCTAssertFalse(toolbar.buttons["reverseSortOrder"].exists)
            XCTAssertFalse(toolbar.buttons["toolbarQuickLook"].exists)
            let tab = window.buttons["newLocationTab"]
            XCTAssertEqual(toolbar.frame.minY, window.frame.minY, accuracy: 1)
            XCTAssertGreaterThan(toolbar.frame.height, 0)
            XCTAssertGreaterThanOrEqual(tab.frame.minY, toolbar.frame.maxY - 1)
            XCTAssertFalse(toolbar.buttons["editPath"].exists)
            let controls = [window.buttons["goBack"], window.buttons["goForward"],
                            window.buttons["toolbar-parent"], window.buttons["breadcrumb.root"], edit]
            for control in controls {
                XCTAssertFalse(toolbar.buttons[control.identifier].exists)
                XCTAssertEqual(control.frame.midY, edit.frame.midY, accuracy: 2)
                XCTAssertGreaterThan(control.frame.minY, tab.frame.maxY)
            }
            for (left, right) in zip(controls, controls.dropFirst()) {
                XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX + 1)
            }
            XCTAssertGreaterThanOrEqual(edit.frame.width, 36)
            XCTAssertLessThan(edit.frame.maxY, window.outlines.firstMatch.frame.minY)
            captureWindow(window, named: "紧凑标题栏与面板导航 \(width) pt")
        }
    }

    @MainActor
    func testToolbarViewMenuAndMenuBarShareSortOrder() {
        let app = launchBrowser()
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        XCTAssertTrue(toolbar.waitForExistence(timeout: 5))
        XCTAssertEqual(window.toolbars.count, 1)
        XCTAssertFalse(window.buttons["goBack"].isEnabled)
        XCTAssertFalse(window.buttons["goForward"].isEnabled)
        XCTAssertFalse(toolbar.buttons["commandSearch"].exists)
        let view = toolbar.descendants(matching: .any)["viewOptions"]
        XCTAssertTrue(view.exists, toolbar.debugDescription)
        XCTAssertFalse(toolbar.buttons["reverseSortOrder"].exists)

        let names = ["Notes.md", "Photo 2.jpg", "Photo 10.jpg", "Report.pdf"]
        func visibleOrder() -> [String] {
            let rows = names.map { name in
                let row = window.staticTexts[name]
                XCTAssertTrue(row.exists, "Missing row: \(name)")
                return (name: name, y: row.frame.midY)
            }
            XCTAssertEqual(Set(rows.map(\.y)).count, names.count)
            return rows.sorted { $0.y < $1.y }.map(\.name)
        }
        XCTAssertEqual(visibleOrder(), names)
        view.click()
        window.menuItems["反转名称排序"].click()
        XCTAssertEqual(visibleOrder(), Array(names.reversed()))
        reverseNameSort(in: app)
        XCTAssertEqual(visibleOrder(), names)
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "T009 - 视图菜单与显示菜单各反转一次"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testSortingRequiresLoadedDirectory() {
        let app = launchBrowser(location: "unreadable")
        XCTAssertTrue(app.buttons["retryDirectoryLoad"].waitForExistence(timeout: 5))
        let window = app.windows.firstMatch
        window.toolbars.descendants(matching: .any)["viewOptions"].click()
        let sort = window.menuItems["反转名称排序"]
        XCTAssertTrue(sort.exists)
        XCTAssertFalse(sort.isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.menuBars.menuBarItems["View"].click()
        XCTAssertFalse(app.menuBars.menuItems["反转名称排序"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
    }

    @MainActor
    private func launchBrowser(location: String = "root") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"]
        app.launchEnvironment["FOLIO_TEST_BROWSER_LOCATION"] = location
        app.launch()
        return app
    }
}
