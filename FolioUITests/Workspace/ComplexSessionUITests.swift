import XCTest

@MainActor
final class ComplexSessionUITests: XCTestCase {
    func testRestoreLinkedRootsFloatingInspectorAndLockedTarget() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        for name in ["Alpha", "Beta"] {
            let shared = fixture.directory.appending(path: name + "/Common")
            let deep = shared.appending(path: "Deep")
            try files.createDirectory(at: deep, withIntermediateDirectories: true)
            try Data().write(to: shared.appending(path: name + ".txt"))
            try Data().write(to: deep.appending(path: "In" + name + ".txt"))
        }
        try Data().write(to: fixture.directory.appending(path: "Other.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let rows = window.outlineRows.staticTexts
        let menu = window.descendants(matching: .any)["paneDirection"]
        let dock = app.buttons["dockToolPane"]
        let inspector = app.descendants(matching: .any)["inspectorName"]
        func command(_ title: String) {
            menu.click()
            let action = app.menuItems[title]
            XCTAssertTrue(action.waitForExistence(timeout: 4), app.debugDescription)
            XCTAssertTrue(action.isEnabled)
            action.click()
        }
        func group(_ name: String) {
            command("新建联动组…")
            let field = window.textFields["paneLinkName"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.click()
            field.typeText(name)
            window.buttons["创建"].click()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        }
        func restart(whileClosed: () throws -> Void = {}) throws {
            app.typeKey("q", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
            try whileClosed()
            app.launch()
            XCTAssertTrue(rows["Other.txt"].waitForExistence(timeout: 8), app.debugDescription)
        }
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        XCTAssertTrue(rows["Alpha"].waitForExistence(timeout: 8))
        rows["Alpha"].doubleClick()
        XCTAssertTrue(rows["Common"].waitForExistence(timeout: 5))
        group("Print")
        command("向下拆分面板")
        XCTAssertTrue(rows["Beta"].waitForExistence(timeout: 5))
        rows["Beta"].doubleClick()
        let common = rows.matching(identifier: "Common")
        XCTAssertTrue(common.element(boundBy: 1).waitForExistence(timeout: 5))
        command("加入「Print」 · 蓝色")
        common.element(boundBy: 0).doubleClick()
        XCTAssertTrue(rows["Beta.txt"].waitForExistence(timeout: 5))
        rows["Beta.txt"].click()
        command("锁定目标")
        command("新建检查器面板")
        window.descendants(matching: .any)["toolFollowMenu"].click()
        app.menuItems["联动组「Print」 · 蓝色"].click()
        window.buttons["floatToolPane"].click()
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        XCTAssertTrue(inspector.wait(for: \.label, toEqual: "名称，Beta.txt", timeout: 5))
        command("向右拆分面板")
        XCTAssertTrue(rows["Other.txt"].waitForExistence(timeout: 5))
        group("Web")
        rows["Other.txt"].click()

        try restart()
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        XCTAssertTrue(rows["Beta.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(rows["Alpha.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(inspector.wait(for: \.label, toEqual: "名称，Beta.txt", timeout: 5))
        XCTAssertEqual(window.descendants(matching: .any).matching(identifier: "paneLinkGroup").count, 3)
        capture("T158 重启后第二组活动，浮动检查器仍跟随第一组")
        menu.click()
        let destination = fixture.directory.appending(path: "Alpha/Common").path
        XCTAssertTrue(app.menuItems["目标  \(destination)（已锁定）"].exists, app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        rows.matching(identifier: "Deep").element(boundBy: 0).doubleClick()
        XCTAssertTrue(rows["InAlpha.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(rows["InBeta.txt"].waitForExistence(timeout: 5))
        rows["InAlpha.txt"].click()
        XCTAssertTrue(inspector.wait(for: \.label, toEqual: "名称，InAlpha.txt", timeout: 5))
        rows["Other.txt"].click()
        XCTAssertEqual(inspector.label, "名称，InAlpha.txt")
        capture("T158 第一组路径联动和检查器切换，第二组位置不变")
        dock.click()
        XCTAssertTrue(window.buttons["floatToolPane"].waitForExistence(timeout: 5))
        captureWindow(window, named: "T158 停靠回嵌套布局")

        try restart {
            let original = fixture.directory.appending(path: "Alpha/Common/Deep")
            try files.moveItem(at: original, to: fixture.root.appending(path: "Moved"))
            try files.createDirectory(at: original, withIntermediateDirectories: false)
            try Data().write(to: original.appending(path: "Replacement.txt"))
        }
        XCTAssertTrue(window.buttons["returnToStart"].waitForExistence(timeout: 8))
        XCTAssertTrue(rows["InBeta.txt"].waitForExistence(timeout: 5))
        XCTAssertFalse(rows["Replacement.txt"].exists)
        rows["Other.txt"].click()
        menu.click()
        XCTAssertTrue(window.menuItems["目标文件夹不可用，请重新选择。"].waitForExistence(timeout: 4))
        XCTAssertFalse(window.menuItems["复制到目标（请重新选择）…"].isEnabled)
        captureWindow(window, named: "T158 原路径被替换，拒绝向同名目录或其他栏复制")
        app.typeKey(.escape, modifierFlags: [])
    }
}
