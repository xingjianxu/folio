import AppKit
import XCTest

@MainActor
final class ShortcutPresetUITests: XCTestCase {
    func testPermanentDeleteRebindingReplacesTheAutomaticShortcut() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data("keep".utf8).write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let file = window.outlineRows.staticTexts["Keep.txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))

        let settings = openEditor(in: app)
        let search = settings.textFields["shortcut-search"]
        search.click()
        search.typeText("permanentDelete")
        let automatic = settings.buttons["edit-⇧⌘⌫-browser"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 5), settings.debugDescription)
        automatic.click()
        let input = app.textFields["shortcut-keys"]
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        app.buttons["录制按键"].click()
        app.typeKey(.delete, modifierFlags: [.control, .command])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(input.value as? String, "⌃⌘⌫")
        app.buttons["apply-shortcut"].click()
        XCTAssertTrue(input.waitForNonExistence(timeout: 5))
        XCTAssertTrue(settings.buttons["edit-⌃⌘⌫-browser"].exists)
        XCTAssertFalse(automatic.exists)

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
        file.click()
        let confirm = app.buttons["confirmDelete"]
        app.typeKey(.delete, modifierFlags: [.command, .shift])
        XCTAssertFalse(confirm.exists)
        app.typeKey(.delete, modifierFlags: [.control, .command])
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["永久删除 · 1 项，无法恢复"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(file.exists)
    }

    func testRebindReopenClosedTabInExistingWindow() {
        continueAfterFailure = false
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let cover = window.outlineRows.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 6))
        app.typeKey("t", modifierFlags: .command)
        window.buttons["sidebar.cover"].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(notes.waitForExistence(timeout: 3))

        let settings = openEditor(in: app)
        let search = settings.textFields["shortcut-search"]
        search.click()
        search.typeText("window.reopenClosedTab")
        settings.buttons["edit-⇧⌘T-browser"].click()
        let input = app.textFields["shortcut-keys"]
        input.click()
        input.typeKey("a", modifierFlags: .command)
        input.typeText("ctrl+cmd+j")
        app.buttons["apply-shortcut"].click()
        XCTAssertTrue(input.waitForNonExistence(timeout: 4))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
        notes.click()
        app.typeKey("t", modifierFlags: [.shift, .command])
        XCTAssertTrue(notes.exists)
        app.typeKey("j", modifierFlags: [.control, .command])
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
    }

    func testCustomSequenceStartingWithReturnTakesPriorityOverFileListOpen() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Return Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Inside Folder.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let directory = window.outlineRows.staticTexts[folder.lastPathComponent]
        XCTAssertTrue(directory.waitForExistence(timeout: 8))
        let settings = openEditor(in: app)
        let search = settings.textFields["shortcut-search"]
        search.click()
        search.typeText("cmd+t")
        settings.buttons["edit-⌘T-browser"].click()
        let keys = app.textFields["shortcut-keys"]
        app.buttons["录制按键"].click()
        app.typeKey(.return, modifierFlags: [])
        app.typeKey("r", modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(keys.value as? String, "↩ R")
        app.buttons["apply-shortcut"].click()
        XCTAssertTrue(keys.waitForNonExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))

        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        directory.click()
        XCTAssertEqual(tabs.count, 1)
        app.typeKey(.return, modifierFlags: [])
        app.typeKey("r", modifierFlags: [])
        XCTAssertTrue(tabs.element(boundBy: 1).waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertTrue(directory.exists)
        XCTAssertFalse(window.outlineRows.staticTexts["Inside Folder.txt"].exists)
    }

    func testNewBindingAndUnbindingCloseAcrossWindows() {
        continueAfterFailure = false
        let app = launchFolio(location: "album")
        let windows = app.windows.containing(.button, identifier: "toggleSplitPane")
        let first = windows.containing(.staticText, identifier: "Notes.md").firstMatch
        let second = windows.containing(.staticText, identifier: "Project.pdf").firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 6))
        second.buttons["sidebar.root"].click()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertEqual(windows.count, 2)
        let settings = openEditor(in: app)
        let search = settings.textFields["shortcut-search"]
        search.click()
        search.typeText("cmd+w")
        settings.buttons["edit-⌘W-browser"].click()
        app.buttons["移除键位"].firstMatch.click()
        XCTAssertTrue(app.textFields["shortcut-keys"].waitForNonExistence(timeout: 4))
        search.click()
        search.typeText("window.closeTab")
        let unbound = settings.buttons["bind-window.closeTab"]
        XCTAssertTrue(unbound.waitForExistence(timeout: 4))
        unbound.click()
        let input = app.textFields["shortcut-keys"]
        input.click()
        input.typeText("ctrl+cmd+j")
        app.buttons["apply-shortcut"].click()
        XCTAssertTrue(input.waitForNonExistence(timeout: 4))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
        for index in 0..<2 {
            if index == 1 {
                app.menuBars.menuBarItems["Window"].click()
                app.menuBars.menuItems["示例文件"].click()
                first.outlineRows.staticTexts["Notes.md"].click()
            } else {
                second.outlineRows.staticTexts["Project.pdf"].click()
            }
            let tabs = windows.firstMatch.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
            ))
            app.typeKey("t", modifierFlags: .command)
            XCTAssertEqual(tabs.count, 2)
            app.typeKey("w", modifierFlags: .command)
            XCTAssertEqual(windows.count, 2)
            XCTAssertEqual(tabs.count, 2)
            app.typeKey("j", modifierFlags: [.control, .command])
            XCTAssertEqual(tabs.count, 1)
        }
        app.typeKey("w", modifierFlags: .command)
        XCTAssertEqual(windows.count, 2)
        app.typeKey("j", modifierFlags: [.control, .command])
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        XCTAssertTrue(second.exists)
    }

    func testFinderViewKeysAndQuickLook() {
        continueAfterFailure = false
        let app = launchFolio()
        let window = app.windows.firstMatch
        let file = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        file.click()
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(window.descendants(matching: .any)["gridItem.Notes.md"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        app.typeKey("y", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["previewTitle"].waitForExistence(timeout: 5))
    }

    func testCloseLocationTabPaneAndWindowAreSeparate() {
        continueAfterFailure = false
        let app = launchFolio()
        let window = app.windows.firstMatch
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertTrue(window.buttons["newLocationTab"].waitForExistence(timeout: 6))
        let original = tabs.firstMatch.identifier
        app.typeKey("t", modifierFlags: .command)
        XCTAssertEqual(tabs.count, 2)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertEqual(tabs.count, 1)
        XCTAssertEqual(tabs.firstMatch.identifier, original)
        app.typeKey("t", modifierFlags: .command)
        tabs.element(boundBy: 1).rightClick()
        app.menuItems["固定标签页"].firstMatch.click()
        app.typeKey("w", modifierFlags: .command)
        let cancel = app.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        cancel.click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 4))
        XCTAssertEqual(tabs.count, 2)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        app.buttons["关闭"].firstMatch.click()
        XCTAssertEqual(tabs.count, 1)
        XCTAssertEqual(tabs.firstMatch.identifier, original)
        let notes = window.outlineRows.staticTexts["Notes.md"]
        notes.click()
        app.typeKey("w", modifierFlags: [.shift, .command])
        XCTAssertTrue(notes.exists)

        window.buttons["toggleSplitPane"].click()
        let marker = window.descendants(matching: .any)["activePaneMarker"]
        XCTAssertTrue(marker.waitForExistence(timeout: 4))
        XCTAssertEqual(marker.label, "当前浏览面板：右栏")
        window.buttons["sidebar.cover"].click()
        let cover = window.outlineRows.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(cover.waitForExistence(timeout: 4))
        cover.click()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(cover.exists && notes.exists)
        XCTAssertEqual(tabs.count, 2)
        app.typeKey("w", modifierFlags: [.shift, .command])
        XCTAssertTrue(cover.waitForNonExistence(timeout: 4))
        XCTAssertTrue(notes.exists)

        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        app.typeKey("q", modifierFlags: .command)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        tabs.firstMatch.rightClick()
        app.menuItems["固定标签页"].firstMatch.click()
        notes.click()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        cancel.click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 4))
        XCTAssertTrue(notes.exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        app.buttons["关闭"].firstMatch.click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5), "确认关闭最后一个固定标签页后应关闭窗口")
        quitFolio(in: app)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }

    func testReverseLookupReplacementSwitchAndDispatch() throws {
        continueAfterFailure = false
        let app = launchFolio()
        let notes = app.windows.firstMatch.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        let settings = openEditor(in: app)
        XCTAssertFalse(app.popUpButtons["input.keyPreset"].exists)
        settings.buttons["add-shortcut"].click()
        let keys = app.textFields["shortcut-keys"]
        let apply = app.buttons["apply-shortcut"]
        keys.click()
        keys.typeText("cmd+space")
        XCTAssertFalse(apply.isEnabled)
        captureWindow(settings, named: "T252 系统占用提示")
        keys.typeKey("a", modifierFlags: .command)
        keys.typeText("ctrl+cmd+r")
        let old = app.sheets.buttons["edit-⌃⌘R-browser"]
        XCTAssertTrue(old.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(apply.isEnabled)
        let conflict = app.staticTexts.matching(NSPredicate(format: "value CONTAINS '冲突'")).firstMatch
        XCTAssertTrue(conflict.exists, app.debugDescription)
        captureWindow(settings, named: "T252 反查反转名称排序")
        apply.click()
        settings.buttons["add-shortcut"].click()
        keys.click()
        keys.typeText("ctrl+cmd+r")
        XCTAssertTrue(old.waitForExistence(timeout: 4))
        XCTAssertFalse(apply.isEnabled)
        XCTAssertFalse(conflict.exists)
        old.click()
        XCTAssertEqual(app.popUpButtons["shortcut-command"].value as? String, "搜索文件或命令")
        app.buttons["录制按键"].click()
        app.typeKey("j", modifierFlags: [.option, .command])
        app.typeKey("r", modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(keys.value as? String, "⌥⌘J R")
        captureWindow(settings, named: "T252 录制新的连续键")
        apply.click()
        XCTAssertTrue(keys.waitForNonExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
        notes.click()
        app.typeKey("j", modifierFlags: [.option, .command])
        app.typeKey("r", modifierFlags: [])
        XCTAssertTrue(app.textFields["commandQuery"].waitForExistence(timeout: 4), app.debugDescription)
        captureWindow(app.windows.firstMatch, named: "T252 原窗口响应新绑定")
    }

    func testExportResetImportAndCancel() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let settings = openEditor(in: app)
        settings.buttons["add-shortcut"].click()
        let keys = app.textFields["shortcut-keys"]
        keys.click()
        keys.typeText("ctrl+cmd+j")
        app.buttons["apply-shortcut"].click()
        let reset = app.buttons["恢复默认键位…"]
        XCTAssertTrue(reset.isEnabled)
        app.buttons["导出…"].click()
        app.selectPath(fixture.root, confirm: "导出")
        let url = fixture.root.appending(path: "Folio macOS.json")
        let written = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: url.path)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [written], timeout: 6), .completed, app.debugDescription)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("⌃⌘J"))
        reset.click()
        app.buttons["恢复默认值"].firstMatch.click()
        XCTAssertFalse(reset.isEnabled)
        for confirm in [false, true] {
            app.buttons["导入…"].click()
            app.selectPath(url, confirm: "选择备份")
            let accept = app.buttons["确认导入"]
            XCTAssertTrue(accept.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(reset.isEnabled)
            captureWindow(settings, named: "T252 导入前确认")
            if confirm { accept.click() } else { app.buttons["取消"].click() }
            XCTAssertTrue(accept.waitForNonExistence(timeout: 4))
            XCTAssertEqual(reset.isEnabled, confirm)
        }
        let search = settings.textFields["shortcut-search"]
        search.click()
        search.typeText("ctrl+cmd+j")
        XCTAssertTrue(app.buttons["edit-⌃⌘J-browser"].waitForExistence(timeout: 4))
        captureWindow(settings, named: "T252 恢复导出的键位")
    }

    private func openEditor(in app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 7))
        app.typeKey(",", modifierFlags: .command)
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.selectSettingsPage("快捷键")
        XCTAssertTrue(settings.buttons["add-shortcut"].waitForExistence(timeout: 5), app.debugDescription)
        return settings
    }
}
