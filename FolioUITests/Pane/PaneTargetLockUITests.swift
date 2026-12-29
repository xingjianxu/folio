import XCTest

@MainActor
final class PaneTargetLockUITests: XCTestCase {
    func testReadOnlyLockedPaneBlocksCopyUntilExplicitSwap() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let menu = window.descendants(matching: .any)["paneDirection"]
        XCTAssertTrue(window.buttons["sidebar.pages"].waitForExistence(timeout: 5))
        window.buttons["sidebar.pages"].click()
        window.buttons["toggleSplitPane"].click()
        menu.click()
        window.menuItems["锁定目标"].click()
        app.typeKey("]", modifierFlags: [.command, .option])
        window.buttons["sidebar.cover"].click()
        XCTAssertTrue(window.outlineRows.staticTexts["封面草稿.pdf"].waitForExistence(timeout: 5))
        window.outlineRows.staticTexts["Report.pdf"].click()
        menu.click()
        XCTAssertTrue(window.menuItems["目标  /设计项目/画册/封面（只读）（已锁定）"].exists)
        XCTAssertTrue(window.menuItems["目标文件夹只读，请重新选择。"].exists)
        XCTAssertFalse(window.menuItems["预演复制到目标"].isEnabled)
        captureWindow(window, named: "T120 锁定栏只读时禁止复制")
        window.menuItems["交换源和目标"].click()
        menu.click()
        XCTAssertTrue(window.menuItems["目标  /示例文件（已锁定）"].exists)
        XCTAssertTrue(window.menuItems["预演复制到目标"].isEnabled)
        captureWindow(window, named: "T120 明确交换后锁定原源栏")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testCopyFromThirdPaneAndReselectAfterClosingLockedPane() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let output = fixture.directory.appending(path: "Output")
        let other = fixture.directory.appending(path: "Other")
        let files = FileManager.default
        for directory in [output, other] {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data().write(to: directory.appending(path: directory.lastPathComponent + ".txt"))
        }
        let input = "Input.txt"
        let content = Data("target lock".utf8)
        try content.write(to: fixture.directory.appending(path: input))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let menu = window.descendants(matching: .any)["paneDirection"]
        let confirm = app.buttons["confirmTransfer"]

        func choose(_ name: String) {
            menu.click()
            let item = window.menuItems[name]
            XCTAssertTrue(item.waitForExistence(timeout: 3), app.debugDescription)
            item.click()
        }
        func open(_ name: String) {
            XCTAssertTrue(rows[name].waitForExistence(timeout: 7), window.debugDescription)
            rows[name].doubleClick()
            XCTAssertTrue(rows[name + ".txt"].waitForExistence(timeout: 5))
        }

        open("Output")
        choose("向右拆分面板")
        open("Other")
        choose("锁定目标")
        choose("向下拆分面板")
        XCTAssertTrue(rows[input].waitForExistence(timeout: 5))
        rows[input].click()
        menu.click()
        let action = window.menuItems["复制到目标  \(output.path)…"]
        XCTAssertTrue(action.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(action.isEnabled)
        captureWindow(window, named: "T120 新源栏菜单保留锁定路径")
        action.click()
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, output.path)
        captureWindow(window, named: "T120 第三栏复制到第一栏")
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        let copy = output.appending(path: input)
        expectation(for: NSPredicate { _, _ in files.fileExists(atPath: copy.path) }, evaluatedWith: app)
        waitForExpectations(timeout: 7)
        XCTAssertEqual(try Data(contentsOf: copy), content)
        XCTAssertFalse(files.fileExists(atPath: other.appending(path: input).path))

        rows["Output.txt"].click()
        menu.click()
        XCTAssertTrue(window.menuItems["锁定的目标栏已成为源，请重新选择目标。"].exists)
        XCTAssertFalse(window.menuItems["复制到目标（请重新选择）…"].isEnabled)
        window.menuItems["关闭当前面板"].click()
        XCTAssertTrue(rows["Output.txt"].waitForNonExistence(timeout: 4))
        rows[input].click()
        app.typeKey("c", modifierFlags: [.control, .shift, .command])
        XCTAssertFalse(confirm.exists)
        menu.click()
        XCTAssertTrue(window.menuItems["锁定的目标栏已关闭，请重新选择目标。"].exists)
        XCTAssertFalse(window.menuItems["移动到目标（请重新选择）…"].isEnabled)
        captureWindow(window, named: "T120 已关闭的锁定栏要求重新选择")
        window.menuItems["选择并锁定目标"].hover()
        let replacement = window.menuItems["上栏  \(other.path)"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 4), app.debugDescription)
        replacement.click()
        menu.click()
        XCTAssertTrue(window.menuItems["目标  \(other.path)（已锁定）"].exists)
        window.menuItems["解除目标锁定"].click()
        app.typeKey("c", modifierFlags: [.control, .shift, .command])
        XCTAssertTrue(confirm.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, other.path)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 4))
        XCTAssertFalse(files.fileExists(atPath: other.appending(path: input).path))
    }
}
