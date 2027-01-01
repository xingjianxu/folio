import XCTest

@MainActor
final class DailyBrowserAcceptanceUITests: XCTestCase {
    func testKeyboardPathPreviewCopyAndUndo() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let source = fixture.directory.appending(path: "Design Drafts")
        let name = "Letter.txt"
        let original = source.appending(path: name)
        let copy = fixture.directory.appending(path: name)
        let text = "Preview and copy this letter."
        let bytes = Data(text.utf8)
        let files = FileManager.default
        try files.createDirectory(at: source, withIntermediateDirectories: false)
        try bytes.write(to: original)
        try fixture.start(withTrashFixture: true)
        // Enable keyboard navigation only for this process, never in system settings.
        let app = fixture.launch(arguments: ["-AppleKeyboardUIMode", "3"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Design Drafts"]
        XCTAssertTrue(folder.waitForExistence(timeout: 8))

        app.typeKey("l", modifierFlags: .command)
        let editor = window.textFields["pathEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4), window.debugDescription)
        captureWindow(window, named: "T109 键盘聚焦编辑路径")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("$PWD/Design D")
        XCTAssertTrue(window.buttons["completePath.Design Drafts"].waitForExistence(timeout: 5))
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertEqual(editor.value as? String, source.path + "/")
        captureWindow(window, named: "T109 键盘补全目录")
        app.typeKey(.return, modifierFlags: [])
        let row = window.outlineRows.containing(.staticText, identifier: name).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
        captureWindow(window, named: "T109 键盘选择源文件")
        app.typeKey(.space, modifierFlags: [])
        let panel = app.windows["Quick Look"]
        let body = panel.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(panel, named: "T109 系统预览源文件正文")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.isSelected)

        // Open the destination in a second pane, then switch back to the source.
        app.typeKey("d", modifierFlags: [.control, .shift, .command])
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        app.typeKey("]", modifierFlags: [.command, .option])
        XCTAssertTrue(window.outlines["源面板文件列表"].outlineRows.staticTexts[name].waitForExistence(timeout: 5))
        XCTAssertTrue(row.isSelected)
        app.typeKey("c", modifierFlags: [.control, .shift, .command])
        let transfer = app.buttons["confirmTransfer"]
        XCTAssertTrue(transfer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.staticTexts["transferOrigin"].value as? String, source.path)
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, fixture.directory.path)
        captureWindow(window, named: "T109 键盘确认复制到目标")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(transfer.waitForNonExistence(timeout: 5))
        let target = window.outlines["目标面板文件列表"].outlineRows.staticTexts[name]
        XCTAssertTrue(target.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        captureWindow(window, named: "T109 两面板均显示文件")

        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.textFields["commandQuery"].waitForExistence(timeout: 4))
        let undo = app.buttons["撤销最近的文件操作"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), app.debugDescription)
        let center = app.windows["commandCenter"]
        for _ in 0..<center.buttons.count {
            if undo.isSelected { break }
            app.typeKey(.downArrow, modifierFlags: [])
        }
        XCTAssertTrue(undo.isSelected, app.debugDescription)
        captureWindow(center, named: "T109 命令中心选择撤销最近的文件操作")
        app.typeKey(.return, modifierFlags: [])
        let confirm = app.buttons["确认撤销"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["将副本「\(copy.path)」移入废纸篓。"].exists, app.debugDescription)
        app.typeKey(.tab, modifierFlags: [])
        captureWindow(window, named: "T109 撤销前核对回收路径")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["2 条记录"].waitForExistence(timeout: 7), app.debugDescription)
        XCTAssertEqual(app.staticTexts["history.status"].value as? String, "撤销 · 已完成")
        captureWindow(window, named: "T109 撤销和复制记录并存")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["history.close"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(target.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.exists)
        XCTAssertTrue(folder.exists)
        XCTAssertFalse(files.fileExists(atPath: copy.path))
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try Data(contentsOf: fixture.data.appending(path: "Studio/" + name)), bytes)
    }

    func testIndependentWindowsPasteConflictAndRecoverAfterRestart() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let name = "Plan.txt"
        let incoming = fixture.directory.appending(path: "Incoming")
        let archive = fixture.directory.appending(path: "Archive")
        for folder in [incoming, archive] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let original = incoming.appending(path: name)
        let existing = archive.appending(path: name)
        let latest = Data("current".utf8)
        let previous = Data("previous".utf8)
        try latest.write(to: original)
        try previous.write(to: existing)
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch()
        defer { app.terminate() }
        let root = app.windows["Fixture"]
        XCTAssertTrue(root.outlineRows.staticTexts["Incoming"].waitForExistence(timeout: 8))
        root.outlineRows.staticTexts["Incoming"].doubleClick()
        let first = app.windows["Incoming"]
        let item = first.outlineRows.containing(.staticText, identifier: name).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        app.typeKey("c", modifierFlags: .command)
        captureWindow(first, named: "T109 第一窗口保留来源选区")
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(root.outlineRows.staticTexts["Archive"].waitForExistence(timeout: 6))
        root.outlineRows.staticTexts["Archive"].doubleClick()
        let second = app.windows["Archive"]
        XCTAssertTrue(second.outlineRows.staticTexts[name].waitForExistence(timeout: 5))
        XCTAssertTrue(item.isSelected)
        XCTAssertEqual(first.buttons["editPath"].value as? String, incoming.path)
        XCTAssertEqual(second.buttons["editPath"].value as? String, archive.path)
        captureWindow(second, named: "T109 第二窗口独立浏览目标")
        app.typeKey("v", modifierFlags: .command)
        let status = second.buttons["jobStatus"]
        XCTAssertTrue(status.wait(for: \.label, toEqual: "等待决定 1", timeout: 7))
        XCTAssertEqual(try Data(contentsOf: existing), previous)
        second.showJobHistory()
        XCTAssertFalse(first.jobDock.exists)
        let keepBoth = app.buttons["keepBoth.0"]
        XCTAssertTrue(keepBoth.waitForExistence(timeout: 5))
        captureWindow(second.jobDock, named: "T109 跨窗口粘贴等待冲突决定")
        keepBoth.click()
        XCTAssertTrue(second.jobDock.staticTexts["已完成"].waitForExistence(timeout: 7))
        second.buttons["collapseJobs"].click()
        let copy = second.outlineRows.staticTexts["Plan 2.txt"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertTrue(item.isSelected)
        XCTAssertEqual(try Data(contentsOf: original), latest)
        XCTAssertEqual(try Data(contentsOf: existing), previous)
        XCTAssertEqual(try Data(contentsOf: archive.appending(path: "Plan 2.txt")), latest)
        app.menuBars.menuBarItems["Window"].click()
        app.menuBars.menuItems["Incoming"].click()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        XCTAssertTrue(copy.exists)
        app.terminate()
        try fixture.start(withTrashFixture: true)
        app.launch()
        XCTAssertTrue(copy.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(second.outlineRows.staticTexts[name].exists)
        XCTAssertEqual(second.buttons["editPath"].value as? String, archive.path)
        XCTAssertEqual(try Data(contentsOf: original), latest)
        XCTAssertEqual(try Data(contentsOf: existing), previous)
        XCTAssertEqual(try Data(contentsOf: archive.appending(path: "Plan 2.txt")), latest)
        captureWindow(second, named: "T109 重新打开 Folio 后保留双方")
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(root.outlineRows.staticTexts["Incoming"].waitForExistence(timeout: 5))
        XCTAssertTrue(root.outlineRows.staticTexts["Archive"].exists)
        XCTAssertFalse(root.outlineRows.staticTexts[name].exists)
    }
}
