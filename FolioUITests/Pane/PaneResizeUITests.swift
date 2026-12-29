import XCTest

@MainActor
final class PaneResizeUITests: XCTestCase {
    func testLockResizeEqualizeSwapAndRestore() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let fields = window.descendants(matching: .any)
        let divider = fields["paneDivider"]
        let marker = fields["activePaneMarker"]
        let cover = window.outlineRows.staticTexts["封面草稿.pdf"]
        let report = window.outlineRows.staticTexts["Report.pdf"]
        XCTAssertTrue(window.buttons["sidebar.cover"].waitForExistence(timeout: 5))
        window.buttons["sidebar.cover"].click()
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(divider.waitForExistence(timeout: 3))
        let initial = divider.frame.midX

        func drag() {
            let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 45, dy: 0)))
        }
        drag()
        XCTAssertGreaterThan(divider.frame.midX, initial + 30)
        divider.doubleClick()
        XCTAssertEqual(divider.frame.midX, initial, accuracy: 2)
        drag()
        let adjusted = divider.frame.midX
        let width = window.frame.maxX - adjusted
        divider.rightClick()
        app.menuItems["锁定右侧宽度"].click()
        drag()
        divider.doubleClick()
        XCTAssertEqual(divider.frame.midX, adjusted, accuracy: 2)
        resizeWindow(window, toWidth: 900)
        XCTAssertEqual(window.frame.maxX - divider.frame.midX, width, accuracy: 2)
        resizeWindow(window, toWidth: 720)
        XCTAssertEqual(window.frame.maxX - divider.frame.midX, width, accuracy: 2)
        captureWindow(window, named: "T113 扩宽再缩回后右侧宽度不变")
        divider.rightClick()
        app.menuItems["解锁右侧宽度"].click()
        let restored = divider.frame.midX
        XCTAssertEqual(window.frame.maxX - restored, width, accuracy: 2)
        report.click()
        choose("与目标面板交换位置", in: app)
        XCTAssertLessThan(report.frame.midX, restored)
        XCTAssertGreaterThan(cover.frame.midX, restored)
        XCTAssertEqual(marker.label, "当前浏览面板：左栏")
        for index in 1...2 {
            choose("最大化当前面板", in: app)
            XCTAssertTrue(divider.waitForNonExistence(timeout: 3))
            XCTAssertFalse(cover.exists)
            XCTAssertTrue(report.exists)
            if index == 1 { captureWindow(window, named: "T113 最大化后保留还原入口") }
            window.buttons["restorePaneLayout"].click()
            XCTAssertTrue(cover.waitForExistence(timeout: 3))
            XCTAssertEqual(divider.frame.midX, restored, accuracy: 2)
            XCTAssertLessThan(report.frame.midX, restored)
            XCTAssertGreaterThan(cover.frame.midX, restored)
            XCTAssertEqual(marker.label, "当前浏览面板：左栏")
        }
        captureWindow(window, named: "T113 两次还原保持交换后的顺序和拖动比例")
    }

    func testVerticalDividerUnlockAndDoubleClick() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        choose("向下拆分面板", in: app)
        let divider = window.descendants(matching: .any)["paneDivider"]
        let initial = divider.frame.midY
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 32)))
        let adjusted = divider.frame.midY
        XCTAssertGreaterThan(adjusted, initial + 20)
        divider.rightClick()
        app.menuItems["锁定上方高度"].click()
        divider.doubleClick()
        XCTAssertEqual(divider.frame.midY, adjusted, accuracy: 2)
        captureWindow(window, named: "T113 锁定上方高度")
        divider.rightClick()
        app.menuItems["解锁上方高度"].click()
        divider.doubleClick()
        XCTAssertEqual(divider.frame.midY, initial, accuracy: 2)
    }

    func testMorePanesThanFitCanStillBeRestoredAndClosed() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let fields = window.descendants(matching: .any)
        let dividers = fields.matching(identifier: "paneDivider")
        XCTAssertTrue(window.buttons["sidebar.cover"].waitForExistence(timeout: 5))
        window.buttons["sidebar.cover"].click()
        for _ in 0..<3 { choose("向右拆分面板", in: app) }
        XCTAssertEqual(dividers.count, 3)
        XCTAssertTrue(fields["paneDirection"].isHittable)
        captureWindow(window, named: "T113 四栏超过可见宽度仍能操作活动面板")
        choose("最大化当前面板", in: app)
        XCTAssertEqual(dividers.count, 0)
        window.buttons["restorePaneLayout"].click()
        XCTAssertEqual(dividers.count, 3)
        choose("关闭当前面板", in: app)
        XCTAssertEqual(dividers.count, 2)
        XCTAssertTrue(window.outlineRows.staticTexts["封面草稿.pdf"].exists)
        captureWindow(window, named: "T113 还原并关闭第四栏后其余三栏可见")
    }

    private func choose(_ action: String, in app: XCUIApplication) {
        let menu = app.windows.firstMatch.descendants(matching: .any)["paneDirection"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.click()
        app.menuItems[action].click()
    }
}
