import XCTest

extension XCUIElement {
    @MainActor var workspaceSwitcher: XCUIElement {
        toolbars.descendants(matching: .any)["toolbarWorkspace"]
    }
}

extension XCTestCase {
    @MainActor
    func resizeWindow(_ window: XCUIElement, toWidth width: Int, file: StaticString = #filePath, line: UInt = #line) {
        let app = XCUIApplication()
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["\(width) pt"].click()
        XCTAssertEqual(window.frame.width, CGFloat(width), file: file, line: line)
    }

    @MainActor
    func expandTaskTabs(in window: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let menu = window.toolbars.descendants(matching: .any)["taskSwitcher"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 4), window.toolbars.debugDescription, file: file, line: line)
        menu.click()
        XCUIApplication().menuItems["展开任务标签栏"].click()
        let tabs = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'taskTab.'"))
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 3), file: file, line: line)
    }

    @MainActor
    func createSpace(_ name: String, in app: XCUIApplication, shortcut: String? = nil) {
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems["工作空间"].hover()
        app.menuBars.menuItems["新建工作空间…"].click()
        saveNewSpace(name, in: app, shortcut: shortcut)
    }

    @MainActor
    func saveNewSpace(_ name: String, in app: XCUIApplication, shortcut: String? = nil) {
        let field = app.textFields["spaceName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.click()
        app.typeText(name)
        if let shortcut {
            let picker = app.popUpButtons["spaceShortcut"]
            picker.click()
            picker.menuItems[shortcut].click()
        }
        app.buttons["saveSpace"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.workspaceSwitcher.waitForExistence(timeout: 5))
    }
}
