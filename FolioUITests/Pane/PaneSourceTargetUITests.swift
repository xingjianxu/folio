import XCTest

final class PaneSourceTargetUITests: XCTestCase {
    @MainActor
    func testReadOnlyTargetSwapAndCollapse() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let split = window.toolbars.buttons["toggleSplitPane"]
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        window.buttons["sidebar.cover"].click()
        split.click()

        let menu = window.descendants(matching: .any)["paneDirection"]
        let preview = app.menuItems["预演复制到目标"]
        let swap = app.menuItems["交换源和目标"]
        XCTAssertTrue(window.staticTexts["paneTarget"].waitForExistence(timeout: 3))
        menu.click()
        XCTAssertTrue(preview.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(preview.isEnabled)
        XCTAssertTrue(app.menuItems["目标  /设计项目/画册/封面（只读）"].exists, app.debugDescription)
        captureWindow(window, named: "T018 只读目标")
        swap.click()

        XCTAssertEqual(window.buttons["sidebar.cover"].value as? String, "已选中")
        menu.click()
        XCTAssertTrue(preview.isEnabled)
        XCTAssertTrue(app.menuItems["源  /设计项目/画册/封面"].exists)
        XCTAssertTrue(app.menuItems["目标  /示例文件"].exists)
        captureWindow(window, named: "T018 交换方向")
        app.typeKey(.escape, modifierFlags: [])

        window.staticTexts["Report.pdf"].click()
        XCTAssertEqual(window.buttons["sidebar.root"].value as? String, "已选中")
        split.click()
        XCTAssertTrue(window.staticTexts["paneTarget"].waitForNonExistence(timeout: 3))
        menu.click()
        XCTAssertFalse(preview.isEnabled)
        XCTAssertFalse(swap.isEnabled)
        XCTAssertTrue(app.menuItems["目标  待选择"].exists)
        captureWindow(window, named: "T018 单栏无目标")
        app.typeKey(.escape, modifierFlags: [])
    }
}
