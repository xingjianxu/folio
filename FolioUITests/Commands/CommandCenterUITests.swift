import XCTest

final class CommandCenterUITests: XCTestCase {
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
        app.typeKey("k", modifierFlags: .command)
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

        app.typeKey("k", modifierFlags: .command)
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
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.staticTexts["封面草稿.pdf"].exists)
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["Notes.md"].waitForExistence(timeout: 3))
        XCTAssertTrue(window.toolbars.buttons["goForward"].isEnabled)
        XCTAssertGreaterThan(window.staticTexts["Notes.md"].frame.midY, window.staticTexts["Report.pdf"].frame.midY)
        captureWindow(window, named: "T026 排序后通过命令历史后退")
    }
}
