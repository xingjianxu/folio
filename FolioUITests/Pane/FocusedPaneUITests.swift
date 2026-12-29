import XCTest

final class FocusedPaneUITests: XCTestCase {
    @MainActor
    func testMenuFollowsLastFileInteractionAcrossToolbarAndInspector() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let toolbar = window.toolbars.firstMatch
        XCTAssertTrue(toolbar.buttons["toggleSplitPane"].waitForExistence(timeout: 5))
        toolbar.buttons["toggleSplitPane"].click()
        let marker = window.descendants(matching: .any)["activePaneMarker"]
        XCTAssertTrue(marker.waitForExistence(timeout: 3), window.debugDescription)

        func rows(_ name: String) -> [XCUIElement] {
            window.staticTexts.matching(identifier: name).allElementsBoundByIndex.sorted {
                $0.frame.minX < $1.frame.minX
            }
        }
        func checkOrder(leftAscending: Bool, rightAscending: Bool) {
            let notes = rows("Notes.md")
            let reports = rows("Report.pdf")
            XCTAssertEqual(notes.count, 2)
            XCTAssertEqual(reports.count, 2)
            XCTAssertEqual(notes[0].frame.midY < reports[0].frame.midY, leftAscending)
            XCTAssertEqual(notes[1].frame.midY < reports[1].frame.midY, rightAscending)
        }
        func reverseFromMenu() {
            app.menuBars.menuBarItems["View"].click()
            app.menuBars.menuItems["反转名称排序"].click()
        }

        checkOrder(leftAscending: true, rightAscending: true)
        rows("Notes.md")[0].click()
        XCTAssertEqual(marker.label, "当前浏览面板：左栏")
        rows("Report.pdf")[1].click()
        XCTAssertEqual(marker.label, "当前浏览面板：右栏")
        reverseFromMenu()
        checkOrder(leftAscending: true, rightAscending: false)
        captureWindow(window, named: "T017 右栏接收菜单命令")

        toolbar.descendants(matching: .any)["viewOptions"].click()
        app.typeKey(.escape, modifierFlags: [])
        toolbar.buttons["toggleInspector"].click()
        let title = window.staticTexts["windowInspectorTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.click()
        reverseFromMenu()
        XCTAssertEqual(marker.label, "当前浏览面板：右栏")
        checkOrder(leftAscending: true, rightAscending: true)
        captureWindow(window, named: "T017 检查器展开后仍作用于右栏")

        toolbar.buttons["toggleInspector"].click()
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
        rows("Notes.md")[0].click()
        toolbar.descendants(matching: .any)["viewOptions"].click()
        window.menuItems["反转名称排序"].click()
        XCTAssertEqual(marker.label, "当前浏览面板：左栏")
        checkOrder(leftAscending: false, rightAscending: true)
    }
}
