import XCTest

@MainActor
final class BrowserCommandUITests: XCTestCase {
    func testCopyRoutesShareSelectionAndTargetAndRejectSameFolder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let output = fixture.directory.appending(path: "Output")
        let input = fixture.directory.appending(path: "Input.txt")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        try Data("content".utf8).write(to: input)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Output"]
        let file = window.outlineRows.staticTexts["Input.txt"]
        XCTAssertTrue(folder.waitForExistence(timeout: 8))
        folder.doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        file.click()

        let confirm = app.buttons["confirmTransfer"]
        let query = app.textFields["commandQuery"]
        for entry in ["菜单", "右键菜单", "快捷键", "命令中心"] {
            switch entry {
            case "菜单":
                app.menuBars.menuBarItems["File"].click()
                app.menuBars.menuItems["复制到目标…"].click()
            case "右键菜单":
                file.rightClick()
                let copy = window.menuItems["复制到目标…"]
                XCTAssertTrue(copy.waitForExistence(timeout: 4), window.debugDescription)
                XCTAssertFalse(window.menuItems["新建文件夹…"].exists)
                captureWindow(window, named: "取消后右击源文件，空目标栏不拦截")
                copy.click()
            case "快捷键":
                app.typeKey("c", modifierFlags: [.control, .shift, .command])
            default:
                app.typeKey("p", modifierFlags: [.command, .shift])
                XCTAssertTrue(query.waitForExistence(timeout: 4), app.debugDescription)
                let copy = app.buttons["复制到目标"]
                XCTAssertTrue(copy.waitForExistence(timeout: 4))
                for _ in 0..<16 {
                    if copy.isSelected { break }
                    app.typeKey(.downArrow, modifierFlags: [])
                }
                XCTAssertTrue(copy.isSelected)
                captureWindow(window, named: "T085 命令中心选择复制")
                app.typeKey(.return, modifierFlags: [])
            }
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(confirm.isEnabled)
            XCTAssertEqual(app.staticTexts["transferOrigin"].value as? String, fixture.directory.path)
            XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, output.path)
            XCTAssertTrue(window.sheets.staticTexts["Input.txt"].exists, window.debugDescription)
            captureWindow(window, named: "T085 \(entry)复核同一源选区与目标")
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 4))
        }

        window.staticTexts["此文件夹为空"].rightClick()
        XCTAssertTrue(window.menuItems["新建文件夹…"].waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertFalse(window.menuItems["复制到目标…"].exists)
        captureWindow(window, named: "空目标栏仍可打开背景菜单")
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("m", modifierFlags: [.control, .shift, .command])
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        let title = app.descendants(matching: .any)["transferTitle"]
        XCTAssertTrue(title.label.contains("移动") || (title.value as? String)?.contains("移动") == true)
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, output.path)
        captureWindow(window, named: "T085 移动快捷键保留目标")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 4))

        app.typeKey("]", modifierFlags: [.command, .option])
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(window.outlineRows.staticTexts.matching(identifier: "Input.txt").element(boundBy: 1)
            .waitForExistence(timeout: 5), window.debugDescription)
        app.typeKey("]", modifierFlags: [.command, .option])
        app.menuBars.menuBarItems["File"].click()
        XCTAssertFalse(app.menuBars.menuItems["复制到目标…"].isEnabled)
        XCTAssertFalse(app.menuBars.menuItems["移动到目标…"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("m", modifierFlags: [.control, .shift, .command])
        XCTAssertFalse(confirm.exists)
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(query.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["复制到目标"].exists)
        XCTAssertFalse(app.buttons["移动到目标"].exists)
        captureWindow(window, named: "T085 同一目录禁用复制移动")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: input), Data("content".utf8))
    }

    func testTextInputKeepsSelectionAndNavigationShortcutsLocal() {
        continueAfterFailure = false
        let app = launchFolio()
        let window = app.windows.firstMatch
        let cover = window.buttons["sidebar.cover"]
        XCTAssertTrue(cover.waitForExistence(timeout: 5))
        cover.click()
        let file = window.outlineRows.staticTexts["封面草稿.pdf"]
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        window.buttons["editPath"].click()
        let editor = window.textFields["pathEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("first")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("draft")
        app.typeKey("[", modifierFlags: .command)
        app.typeKey("p", modifierFlags: [.command, .shift])
        app.typeKey("d", modifierFlags: [.control, .shift, .command])
        XCTAssertEqual(editor.value as? String, "draft")
        XCTAssertFalse(app.textFields["commandQuery"].exists)
        XCTAssertFalse(window.staticTexts["Notes.md"].exists)
        XCTAssertTrue(file.exists)
        XCTAssertFalse(window.outlineRows.firstMatch.isSelected)
        app.menuBars.menuBarItems["浏览"].click()
        XCTAssertFalse(app.menuBars.menuItems["后退"].isEnabled)
        XCTAssertFalse(app.menuBars.menuItems["全选"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        captureWindow(window, named: "T085 路径编辑不触发文件命令")
        window.buttons["cancelPath"].click()
        file.click()
        app.typeKey(.upArrow, modifierFlags: .command)
        XCTAssertTrue(window.outlineRows.staticTexts["Project.pdf"].waitForExistence(timeout: 5))
        app.typeKey("a", modifierFlags: .command)
        let selected = window.outlineRows.matching(NSPredicate(format: "selected == YES"))
        XCTAssertEqual(selected.count, window.outlineRows.count)
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems["清除选择"].click()
        XCTAssertEqual(selected.count, 0)
        captureWindow(window, named: "T085 上级目录全选并清除")
    }
}
