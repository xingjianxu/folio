import XCTest

@MainActor
final class FloatingToolUITests: XCTestCase {
    func testPreviewFloatsWithItsTaskAndReturnsToTheSameDivider() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data("Sailing".utf8).write(to: fixture.directory.appending(path: "Log.txt"))
        try Data("Hiking".utf8).write(to: fixture.directory.appending(path: "Hill.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let windows = app.windows.containing(.button, identifier: "newTaskTab")
        let main = windows.firstMatch
        let row = main.outlineRows.staticTexts["Log.txt"]
        let dock = app.buttons["dockToolPane"]
        let divider = main.descendants(matching: .any)["paneDivider"]
        func content(_ container: XCUIElement, _ text: String) -> XCUIElement {
            container.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
        }

        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        main.descendants(matching: .any)["paneDirection"].click()
        app.menuItems["新建预览面板"].click()
        XCTAssertTrue(content(main, "Sailing").waitForExistence(timeout: 6))
        let initial = divider.frame.midX
        main.buttons["floatToolPane"].click()
        XCTAssertTrue(dock.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(divider.waitForNonExistence(timeout: 4))
        XCTAssertTrue(content(app, "Sailing").waitForExistence(timeout: 6))
        XCTAssertFalse(content(main, "Sailing").exists)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(windows.count, 1)
        main.outlineRows.staticTexts["Hill.txt"].click()
        XCTAssertTrue(content(app, "Hiking").waitForExistence(timeout: 6))
        let screen = XCTAttachment(screenshot: app.screenshot())
        screen.name = "T116 浮动预览跟随主窗口选区"
        screen.lifetime = .keepAlways
        add(screen)

        main.buttons["newTaskTab"].click()
        XCTAssertTrue(dock.waitForNonExistence(timeout: 4))
        expandTaskTabs(in: main)
        let tabs = main.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'taskTab.' AND NOT identifier BEGINSWITH 'taskTab.close.'"
        ))
        tabs.element(boundBy: 0).click()
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        XCTAssertTrue(content(app, "Hiking").waitForExistence(timeout: 6))
        dock.click()
        XCTAssertTrue(content(main, "Hiking").waitForExistence(timeout: 6))
        XCTAssertEqual(divider.frame.midX, initial, accuracy: 2)
        XCTAssertFalse(dock.exists)
        captureWindow(main, named: "T116 切回任务后停靠同一份预览")
    }

    func testCloseOwnerAndReopenMainWindowWithTool() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.containing(.button, identifier: "newTaskTab").firstMatch
        let menu = main.descendants(matching: .any)["paneDirection"]
        let dock = app.buttons["dockToolPane"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.click()
        app.menuItems["新建任务面板"].click()
        main.buttons["floatToolPane"].click()
        XCTAssertTrue(dock.waitForExistence(timeout: 5), app.debugDescription)
        menu.click()
        app.menuItems["停靠所有浮动面板"].click()
        XCTAssertTrue(main.staticTexts["paneJobsTitle"].waitForExistence(timeout: 4))
        main.buttons["floatToolPane"].click()
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        main.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(main.waitForNonExistence(timeout: 5))
        XCTAssertTrue(dock.waitForNonExistence(timeout: 4))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["paneJobsTitle"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.windows.containing(.button, identifier: "newTaskTab").count, 1)
        captureWindow(main, named: "T116 原窗口关闭后重开仍可访问任务面板")
    }
}
