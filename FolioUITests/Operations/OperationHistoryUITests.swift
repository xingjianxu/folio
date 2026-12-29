import XCTest

@MainActor
final class OperationHistoryUITests: XCTestCase {
    func testCancelMenuUndoThenUndoRenameFromFilteredHistory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let original = fixture.directory.appending(path: "Draft.txt")
        try Data("original".utf8).write(to: original)
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let draft = window.outlineRows.staticTexts["Draft.txt"]
        XCTAssertTrue(draft.waitForExistence(timeout: 8))
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.textFields["itemName"].waitForExistence(timeout: 4))
        app.typeText("Archive")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.outlineRows.staticTexts["Archive"].waitForExistence(timeout: 6))
        draft.click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textFields["itemName"].waitForExistence(timeout: 4))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Final.txt")
        app.typeKey(.return, modifierFlags: [])
        let renamed = window.outlineRows.staticTexts["Final.txt"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 6))
        app.menuBars.menuBarItems["File"].click()
        let menu = app.menuBars.menuItems["撤销最近的文件操作…"]
        XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        menu.click()
        let confirm = app.buttons["确认撤销"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "T103 菜单撤销前核对原路径")
        app.buttons["取消"].click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["2 条记录"].exists)
        XCTAssertTrue(renamed.exists)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertTrue(app.staticTexts["history.reason"].firstMatch.waitForExistence(timeout: 5))
        captureWindow(window, named: "T103 取消后仍有两条记录及不可逆原因")
        app.checkBoxes["history.selected"].click()
        XCTAssertTrue(app.staticTexts["1 条记录"].waitForExistence(timeout: 5))
        let filter = app.textFields["history.filter"]
        filter.click()
        app.typeText("Draft")
        XCTAssertTrue(app.staticTexts["1 条记录"].exists)
        captureWindow(window, named: "T103 按文件身份和原名筛选")
        app.buttons["history.undo"].click()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(app.staticTexts["2 条记录"].waitForExistence(timeout: 7), app.debugDescription)
        XCTAssertEqual(app.staticTexts["history.status"].value as? String, "撤销 · 已完成")
        captureWindow(window, named: "T103 撤销完成与原记录并存")
        app.buttons["history.close"].click()
        XCTAssertTrue(draft.waitForExistence(timeout: 6))
        XCTAssertFalse(renamed.exists)
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        captureWindow(window, named: "T103 目录恢复原名")
    }

    func testUndoCopyMovesOnlyTheCopyToIsolatedTrash() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let output = fixture.directory.appending(path: "Output")
        let file = fixture.directory.appending(path: "Input.txt")
        let copy = output.appending(path: "Input.txt")
        let content = Data("content".utf8)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        try content.write(to: file)
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Input.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        app.typeKey("c", modifierFlags: [.control, .shift, .command])
        XCTAssertTrue(app.buttons["Output"].waitForExistence(timeout: 5))
        app.buttons["Output"].click()
        let transfer = app.buttons["confirmTransfer"]
        XCTAssertTrue(transfer.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        transfer.click()
        XCTAssertTrue(transfer.waitForNonExistence(timeout: 6))
        window.outlineRows.staticTexts["Output"].doubleClick()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: copy), content)
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["操作历史…"].click()
        let undo = app.buttons["history.undo"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        undo.click()
        let confirm = app.buttons["确认撤销"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        captureWindow(window, named: "T103 明确只回收副本")
        confirm.click()
        XCTAssertTrue(app.staticTexts["2 条记录"].waitForExistence(timeout: 7), app.debugDescription)
        XCTAssertTrue(app.staticTexts["history.reason"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(undo.isEnabled)
        captureWindow(window, named: "T103 撤销复制后显示回收结果")
        app.buttons["history.close"].click()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 6))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(try Data(contentsOf: file), content)
        XCTAssertEqual(try Data(contentsOf: fixture.data.appending(path: "Studio/Input.txt")), content)
        app.menuBars.menuBarItems["File"].click()
        XCTAssertFalse(app.menuBars.menuItems["撤销最近的文件操作…"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
    }
}

extension OperationHistoryUITests {
    func testSelectiveMoveAndRedoKeepChangedSiblingAndOpenDirectoryPolicy() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Output")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let names = ["One.txt", "Two.txt", "Three.txt"]
        for name in names { try Data(name.utf8).write(to: fixture.directory.appending(path: name)) }
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts[names[0]]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        XCUIElement.perform(withKeyModifiers: .command) {
            for name in names.dropFirst() { window.outlineRows.staticTexts[name].click() }
        }
        window.descendants(matching: .any)["paneDirection"].click()
        window.menuItems["移动到…"].click()
        XCTAssertTrue(app.buttons["Output"].waitForExistence(timeout: 5))
        app.buttons["Output"].click()
        let transfer = app.buttons["confirmTransfer"]
        XCTAssertTrue(transfer.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        transfer.click()
        XCTAssertTrue(first.waitForNonExistence(timeout: 8))
        let changed = folder.appending(path: "Two.txt")
        try Data("modified outside".utf8).write(to: changed)
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["操作历史…"].click()
        let policy = app.buttons["history.policy"]
        XCTAssertTrue(policy.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        policy.click()
        XCTAssertTrue(app.popUpButtons["history.retention"].wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        captureWindow(window, named: "T154 当前目录默认轻量历史")
        app.popUpButtons["history.retention"].click()
        app.menuItems["7 天"].click()
        app.buttons["history.savePolicy"].click()
        let undo = app.buttons["history.undo"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        let disclosure = app.buttons["history.items"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 4), app.debugDescription)
        disclosure.click()
        let checkbox = app.checkBoxes.matching(NSPredicate(format: "label CONTAINS %@", "One.txt")).firstMatch
        XCTAssertTrue(checkbox.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(checkbox.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        let stale = app.checkBoxes.matching(NSPredicate(format: "label CONTAINS %@", "Two.txt")).firstMatch
        XCTAssertTrue(stale.exists)
        XCTAssertFalse(stale.isEnabled)
        checkbox.click()
        captureWindow(window, named: "T154 已更改项禁用，勾选单项撤销")
        undo.click()
        let confirm = app.buttons["确认撤销"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.click()
        let redo = app.buttons["history.redo"].firstMatch
        XCTAssertTrue(redo.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(files.fileExists(atPath: fixture.directory.appending(path: "One.txt").path))
        XCTAssertTrue(files.fileExists(atPath: folder.appending(path: "Three.txt").path))
        captureWindow(window, named: "T154 撤销单项后可重做")
        redo.click()
        XCTAssertTrue(app.buttons["确认重做"].waitForExistence(timeout: 4))
        app.buttons["确认重做"].click()
        XCTAssertTrue(app.staticTexts["3 条记录"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: changed), Data("modified outside".utf8))
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "One.txt")), Data("One.txt".utf8))
        captureWindow(window, named: "T154 重做完成，保留外部改动")
    }
}

extension OperationHistoryUITests {
    func testReopeningPolicyDropsUnsavedEditsAndKeepsTheHistoryFilter() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Notes.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.outlineRows.staticTexts["Notes.txt"].waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["操作历史…"].click()
        let filter = app.textFields["history.filter"]
        XCTAssertTrue(filter.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        filter.click()
        filter.typeText("Notes")
        let open = app.buttons["history.policy"]
        let picker = app.popUpButtons["history.retention"]
        let panel = app.popovers.firstMatch
        XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        open.click()
        XCTAssertTrue(picker.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        let height = panel.frame.height
        XCTAssertGreaterThan(height, 0)
        picker.click()
        app.menuItems["30 天"].click()
        panel.buttons["取消"].click()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 4))
        XCTAssertEqual(filter.value as? String, "Notes")

        XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        open.click()
        XCTAssertTrue(picker.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(picker.value as? String, "不单独启用")
        XCTAssertEqual(panel.frame.height, height, accuracy: 1)
        picker.click()
        app.menuItems["7 天"].click()
        app.buttons["history.savePolicy"].click()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 4))
        XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        open.click()
        XCTAssertTrue(picker.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(picker.value as? String, "7 天")
        XCTAssertEqual(panel.frame.height, height, accuracy: 1)
        panel.buttons["取消"].click()
        XCTAssertEqual(filter.value as? String, "Notes")
    }

    func testSafetyRestoreOnlyWritesAfterConfirmationAndKeepsTrashCopy() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Safety.txt")
        let bytes = Data("saved".utf8)
        try bytes.write(to: file)
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Safety.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["操作历史…"].click()
        let policy = app.buttons["history.policy"]
        XCTAssertTrue(policy.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        policy.click()
        let retention = app.popUpButtons["history.retention"]
        XCTAssertTrue(retention.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        retention.click()
        app.menuItems["7 天"].click()
        app.buttons["history.savePolicy"].click()
        XCTAssertTrue(retention.waitForNonExistence(timeout: 5))
        app.buttons["history.close"].click()
        row.click()
        app.typeKey(.delete, modifierFlags: .command)
        XCTAssertTrue(app.buttons["confirmDelete"].waitForExistence(timeout: 5))
        app.buttons["confirmDelete"].click()
        XCTAssertTrue(row.waitForNonExistence(timeout: 6))
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["操作历史…"].click()
        let check = app.buttons["history.safetyCheck"]
        let confirm = app.buttons["确认恢复"]
        for cancel in [true, false] {
            XCTAssertTrue(check.waitForExistence(timeout: 6), app.debugDescription)
            check.click()
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            if cancel {
                captureWindow(window, named: "T154 恢复前核对原位置与到期时间")
                app.buttons["取消"].click()
                XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            } else {
                confirm.click()
            }
        }
        XCTAssertTrue(app.staticTexts["history.status"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try Data(contentsOf: fixture.data.appending(path: "Studio/Safety.txt")), bytes)
        app.buttons["history.close"].click()
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        captureWindow(window, named: "T154 用户确认后恢复旧内容")
    }
}
