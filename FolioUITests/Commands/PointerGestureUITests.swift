import XCTest

@MainActor
final class PointerGestureUITests: XCTestCase {
    func testMapFileGestureAndKeepContextMenuForCancellation() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for file in ["A.txt", "B.txt"] { try Data().write(to: fixture.directory.appending(path: file)) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let browser = app.windows.firstMatch
        let a = browser.outlineRows.staticTexts["A.txt"]
        let b = browser.outlineRows.staticTexts["B.txt"]
        XCTAssertTrue(a.waitForExistence(timeout: 8))
        XCTAssertLessThan(a.frame.minY, b.frame.minY)
        app.typeKey(",", modifierFlags: .command)
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        window.selectSettingsPage("鼠标与触控板")
        let toggle = window.checkBoxes["input.pointerGestures"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // The restored window can put the first control under a system overlay.
        // Move the title bar away from the right edge before trying a real click.
        if !toggle.isHittable && window.frame.minX > 100 {
            let title = window.toolbars.firstMatch.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.5))
            title.click(forDuration: 0.2, thenDragTo: title.withOffset(.init(dx: 100 - window.frame.minX, dy: 0)))
        }
        XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 5), window.debugDescription)
        XCTAssertEqual(toggle.value as? Int, 0)
        toggle.click()
        XCTAssertEqual(toggle.value as? Int, 1)
        window.buttons["input.pointerMappings"].click()
        let editor = app.sheets.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        func choose(_ id: String, _ name: String) {
            editor.popUpButtons["pointer-" + id].click()
            editor.menuItems[name].click()
        }
        choose("panel", "当前面板")
        choose("object", "文件")
        choose("R", "反转名称排序")
        choose("sideBack", "上级文件夹")
        captureWindow(window, named: "T253 当前面板的文件轨迹和侧键")
        editor.buttons["保存"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        XCTAssertTrue(window.buttons["reset-input.pointerMappings"].waitForExistence(timeout: 4))
        captureWindow(window, named: "T253 已启用轨迹")
        window.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.waitForNonExistence(timeout: 4))

        // Control-click is macOS's keyboard equivalent for a secondary click.
        let start = a.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        let timer = Timer.scheduledTimer(withTimeInterval: 1.3, repeats: false) { _ in
            MainActor.assumeIsolated {
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "T253 松开前的轨迹提示"
                shot.lifetime = .keepAlways
                XCTContext.runActivity(named: "检查轨迹提示") { $0.add(shot) }
            }
        }
        XCUIElement.perform(withKeyModifiers: [.option, .control]) {
            start.click(forDuration: 0.2, thenDragTo: start.withOffset(.init(dx: 115, dy: 0)),
                        withVelocity: .slow, thenHoldForDuration: 1.4)
        }
        timer.invalidate()
        captureWindow(browser, named: "T253 向右轨迹反转排序")
        XCTAssertLessThan(b.frame.minY, a.frame.minY)
        let rename = browser.menuItems["重命名…"]
        XCUIElement.perform(withKeyModifiers: [.option, .control]) {
            start.click(forDuration: 0.2, thenDragTo: start.withOffset(.init(dx: 0, dy: 80)))
        }
        XCTAssertTrue(rename.waitForExistence(timeout: 4))
        captureWindow(browser, named: "T253 未绑定的向下轨迹显示文件菜单")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rename.waitForNonExistence(timeout: 4))
        XCUIElement.perform(withKeyModifiers: .option) { a.rightClick() }
        XCTAssertTrue(rename.waitForExistence(timeout: 4))
        captureWindow(browser, named: "T253 未形成轨迹时仍有右键菜单")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rename.waitForNonExistence(timeout: 4))
        a.rightClick()
        XCTAssertTrue(rename.waitForExistence(timeout: 4))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertLessThan(b.frame.minY, a.frame.minY)
    }
}
