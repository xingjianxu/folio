import XCTest

final class PaneLayoutUITests: XCTestCase {
    @MainActor
    func testResizeRestoreTaskAndCollapseToActivePane() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let split = window.toolbars.buttons["toggleSplitPane"]
        XCTAssertTrue(split.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(window.toolbars.descendants(matching: .any)["viewOptions"].isHittable)
        XCTAssertTrue(window.toolbars.buttons["toggleInspector"].isHittable)
        window.buttons["sidebar.cover"].click()
        let cover = window.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        split.click()
        let report = window.staticTexts["Report.pdf"]
        XCTAssertTrue(report.waitForExistence(timeout: 3))
        let divider = window.descendants(matching: .any)["paneDivider"]
        XCTAssertTrue(divider.exists, window.debugDescription)
        let initial = divider.frame.midX
        XCTAssertLessThan(cover.frame.midX, initial)
        XCTAssertGreaterThan(report.frame.midX, initial)
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 55, dy: 0)))
        let dragged = divider.frame.midX
        XCTAssertGreaterThan(dragged, initial + 35)
        captureWindow(window, named: "T016 拖动分隔线")

        window.buttons["newTaskTab"].click()
        expandTaskTabs(in: window)
        XCTAssertTrue(divider.waitForNonExistence(timeout: 3))
        XCTAssertFalse(cover.exists)
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'taskTab.' AND NOT identifier BEGINSWITH 'taskTab.close.'"
        ))
        tabs.element(boundBy: 0).click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertTrue(report.exists)
        XCTAssertEqual(divider.frame.midX, dragged, accuracy: 2)
        captureWindow(window, named: "T016 切换上层任务后恢复双栏及比例")

        cover.click()
        XCTAssertEqual(window.buttons["sidebar.cover"].value as? String, "已选中")
        report.click()
        XCTAssertEqual(window.buttons["sidebar.root"].value as? String, "已选中")
        window.buttons["sidebar.pages"].click()
        let pages = window.staticTexts["内页草稿.pdf"]
        XCTAssertTrue(pages.waitForExistence(timeout: 3))
        XCTAssertTrue(cover.exists)
        split.click()
        XCTAssertTrue(divider.waitForNonExistence(timeout: 3))
        XCTAssertFalse(cover.exists)
        XCTAssertTrue(pages.exists)
        XCTAssertTrue(window.buttons["breadcrumb.pages"].exists)
        captureWindow(window, named: "T016 收起后保留活动右栏")
    }
}
