import XCTest

@MainActor
final class PointerInputUITests: XCTestCase {
    func testWheelScrollsFileListWithoutSwitchingTabs() {
        let app = launchFolio(arguments: ["--test-scroll-browser-items", "-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        // A previous transfer test can leave the window at the screen's right edge.
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }
        let add = window.buttons["newLocationTab"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()
        window.buttons["sidebar.cover"].click()
        let cover = window.outlineRows.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        // Scroll the blank space after the last tab, then move straight to the file list.
        let blank = tabs.element(boundBy: 1).coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 40, dy: 0))
        blank.hover()
        blank.scroll(byDeltaX: 0, deltaY: 80)
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let last = window.outlineRows.staticTexts["Sample 40.txt"]
        XCTAssertTrue(notes.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertFalse(last.isHittable)
        notes.scroll(byDeltaX: 0, deltaY: -2400)
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 4))
        last.scroll(byDeltaX: 0, deltaY: -80)
        XCTAssertTrue(last.isHittable)
        XCTAssertFalse(cover.exists)
        blank.hover()
        blank.scroll(byDeltaX: 0, deltaY: -80)
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
    }

    func testWheelStaysInPointedPaneWithTaskTabsExpanded() {
        let app = launchFolio(arguments: ["--test-scroll-browser-items", "-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        window.buttons["newLocationTab"].click()
        window.buttons["sidebar.cover"].click()
        window.toolbars.buttons["toggleSplitPane"].click()
        window.buttons["newTaskTab"].click()
        expandTaskTabs(in: window)
        let tasks = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'taskTab.' AND NOT identifier BEGINSWITH 'taskTab.close.'"
        ))
        tasks.element(boundBy: 1).hover()
        tasks.element(boundBy: 1).scroll(byDeltaX: 0, deltaY: 80)
        let cover = window.outlineRows.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.wait(for: \.isHittable, toEqual: true, timeout: 4))
        notes.scroll(byDeltaX: 0, deltaY: 80)
        XCTAssertTrue(cover.exists)
        notes.scroll(byDeltaX: 0, deltaY: -2400)
        let last = window.outlineRows.staticTexts["Sample 40.txt"]
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(cover.exists)
        XCTAssertEqual(tasks.element(boundBy: 0).value as? String, "已选中")
    }

    func testWheelZoomAndHorizontalScroll() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let row = window.outlineRows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let height = row.frame.height
        XCUIElement.perform(withKeyModifiers: .command) {
            row.scroll(byDeltaX: 0, deltaY: 80)
        }
        captureWindow(window, named: "T089 滚轮缩放")
        XCTAssertGreaterThan(row.frame.height, height)
        window.buttons["toggleInspector"].click()
        let modified = window.staticTexts["修改时间"]
        XCTAssertTrue(modified.waitForNonExistence(timeout: 4))
        XCUIElement.perform(withKeyModifiers: .shift) {
            row.scroll(byDeltaX: 0, deltaY: -320)
        }
        captureWindow(window, named: "T089 横滚显示修改时间")
        XCTAssertTrue(modified.isHittable)
    }

    func testWheelSwitchesLocationTabs() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let add = window.buttons["newLocationTab"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()
        window.buttons["sidebar.cover"].click()
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertTrue(window.outlineRows.staticTexts["封面草稿.pdf"].waitForExistence(timeout: 4))
        XCTAssertEqual(tabs.count, 2)
        tabs.element(boundBy: 1).hover()
        tabs.element(boundBy: 1).scroll(byDeltaX: 0, deltaY: 80)
        XCTAssertTrue(window.outlineRows.staticTexts["Notes.md"].waitForExistence(timeout: 4))
        captureWindow(window, named: "T089 滚轮切换标签")
    }

    func testClickingEmptyFolderBackgroundKeepsCurrentDirectory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Artwork"]
        XCTAssertTrue(folder.waitForExistence(timeout: 8))
        folder.doubleClick()
        let empty = window.staticTexts["此文件夹为空"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        empty.click()
        XCTAssertTrue(empty.exists)
        empty.doubleClick()
        XCTAssertTrue(empty.exists)
        XCTAssertFalse(folder.exists)
    }

    func testClickingBlankListKeepsCurrentDirectory() {
        let app = launchFolio(location: "cover")
        let window = app.windows.firstMatch
        let file = window.outlineRows.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        let blank = file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 80))
        blank.click()
        XCTAssertTrue(file.exists)
        blank.doubleClick()
        XCTAssertTrue(file.exists)
        XCTAssertFalse(window.toolbars.buttons["goBack"].isEnabled)
    }

    func testClickAndDoubleClickBesideAddressBarKeepTabCount() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        let address = toolbar.buttons["editPath"]
        let view = toolbar.descendants(matching: .any)["viewOptions"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertTrue(view.exists)
        XCTAssertLessThan(address.frame.maxX, view.frame.minX, toolbar.debugDescription)
        let blank = address.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: (view.frame.minX - address.frame.maxX) / 2, dy: 0))
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertEqual(tabs.count, 1)
        blank.click()
        XCTAssertEqual(tabs.count, 1)
        XCTAssertFalse(toolbar.textFields["pathEditor"].exists)
        blank.doubleClick()
        XCTAssertEqual(tabs.count, 1)
        XCTAssertFalse(toolbar.textFields["pathEditor"].exists)
    }

    func testDoubleClickBlankTabStripAddsTab() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.buttons["newLocationTab"].waitForExistence(timeout: 5))
        window.buttons["newLocationTab"].click()
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        tabs.element(boundBy: 1).coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 40, dy: 0)).doubleClick()
        XCTAssertEqual(tabs.count, 3)
        captureWindow(window, named: "T089 标签栏空白双击")
    }
}
