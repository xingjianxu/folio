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
            if width == 640 { window.buttons["newTaskTab"].click() }
            resizeWindow(window, toWidth: width)
            XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 3), toolbar.debugDescription)
            let inspector = toolbar.buttons["toggleInspector"]
            XCTAssertTrue(inspector.isHittable, toolbar.debugDescription)
            XCTAssertLessThanOrEqual(inspector.frame.maxX, menu.frame.minX + 1, toolbar.debugDescription)
            XCTAssertTrue(toolbar.buttons["editPath"].isHittable, toolbar.debugDescription)
            if width <= 640 {
                XCTAssertTrue(toolbar.descendants(matching: .any)["taskSwitcher"].isHittable, toolbar.debugDescription)
            }
            XCTAssertEqual(menu.value as? String, "默认空间")
            menu.click()
            XCTAssertTrue(menu.menuItems["默认空间"].exists, toolbar.debugDescription)
            app.typeKey(.escape, modifierFlags: [])
        }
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
    func testSharedAddressAndControlsFitWindowWidths() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        let edit = toolbar.buttons["editPath"]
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
            XCTAssertTrue(toolbar.buttons["toolbar-parent"].exists, toolbar.debugDescription)
            let controls = [toolbar.buttons["goBack"], toolbar.buttons["goForward"],
                            toolbar.buttons["toolbar-parent"], toolbar.buttons["breadcrumb.root"], edit,
                            toolbar.descendants(matching: .any)["viewOptions"].firstMatch,
                            toolbar.buttons["toggleSplitPane"], toolbar.buttons["toggleInspector"]]
            for (left, right) in zip(controls, controls.dropFirst()) {
                XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX + 1, toolbar.debugDescription)
            }
            XCTAssertGreaterThanOrEqual(edit.frame.width, 36, toolbar.debugDescription)
            XCTAssertLessThan(edit.frame.maxY, window.buttons["newLocationTab"].frame.midY)
            captureWindow(window, named: "共享地址栏 \(width) pt")
        }
    }

    @MainActor
    func testToolbarViewMenuAndMenuBarShareSortOrder() {
        let app = launchBrowser()
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        XCTAssertTrue(toolbar.waitForExistence(timeout: 5))
        XCTAssertEqual(window.toolbars.count, 1)
        XCTAssertFalse(toolbar.buttons["goBack"].isEnabled)
        XCTAssertFalse(toolbar.buttons["goForward"].isEnabled)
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
