import AppKit
import XCTest

@MainActor
final class TerminalPanelUITests: XCTestCase {
    func testInputPasteSwitchCollapseAndEndASeparateShell() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        let app = fixture.launch(arguments: ["-FolioTestTerminal"])
        defer {
            if app.state == .runningForeground { app.typeKey("q", modifierFlags: .command) }
            if !app.wait(for: .notRunning, timeout: 5) { app.terminate() }
        }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Keep.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()

        func choose(_ title: String, from identifier: String) {
            let button = window.descendants(matching: .any)[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: 4), window.debugDescription)
            button.click()
            let action = app.menuItems[title]
            XCTAssertTrue(action.waitForExistence(timeout: 4), app.debugDescription)
            XCTAssertTrue(action.isEnabled)
            action.click()
        }

        let screen = window.descendants(matching: .any)["terminalScreen"]
        func check(_ text: String) {
            let result = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 5), "终端输出 \(String(describing: screen.value))")
            XCTAssertFalse(window.staticTexts["filterQuery"].exists)
            XCTAssertTrue(row.exists)
        }

        choose("新建终端面板", from: "paneDirection")
        XCTAssertTrue(screen.waitForExistence(timeout: 5), window.debugDescription)
        screen.click()
        app.typeText("echo first")
        app.typeKey(.return, modifierFlags: [])
        check("first")
        let board = NSPasteboard.general
        board.clearContents()
        XCTAssertTrue(board.setString("echo 中文", forType: .string))
        app.typeKey("v", modifierFlags: .command)
        app.typeKey(.return, modifierFlags: [])
        check("中文")
        app.typeKey("k", modifierFlags: .command)
        XCTAssertFalse(app.textFields["commandQuery"].exists)
        captureWindow(window, named: "T131 终端输入与粘贴，文件列表未过滤")

        choose("新建会话", from: "terminalSessions")
        screen.click()
        app.typeText("echo second")
        app.typeKey(.return, modifierFlags: [])
        check("second")
        XCTAssertFalse((screen.value as? String)?.contains("first") == true)
        choose("切换到终端 1", from: "terminalSessions")
        check("first")
        choose("结束此会话", from: "terminalSessions")
        XCTAssertTrue(window.staticTexts["terminalEnded"].waitForExistence(timeout: 5))
        captureWindow(window, named: "T131 仅结束第一个会话")
        window.buttons["closeToolPane"].click()
        XCTAssertTrue(screen.waitForNonExistence(timeout: 4))
        choose("恢复终端 2", from: "paneDirection")
        check("second")
        screen.click()
        app.typeText("pwd")
        app.typeKey(.return, modifierFlags: [])
        check("$ pwd")
        // 终端的辅助功能文本按屏幕列宽换行。仅拼接两个提示符间的路径，并校验完整目录。
        func printedDirectory() -> String? {
            guard let text = screen.value as? String,
                  let command = text.range(of: "$ pwd\n", options: .backwards) else { return nil }
            let output = text[command.upperBound...]
            guard let prompt = output.range(of: "\n$") else { return nil }
            return output[..<prompt.lowerBound].replacingOccurrences(of: "\n", with: "")
        }
        let deadline = Date().addingTimeInterval(5)
        while printedDirectory() == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(printedDirectory(), fixture.directory.path, "终端输出 \(String(describing: screen.value))")
        captureWindow(window, named: "T131 展开第二个会话，原输出与工作目录仍在")
        row.click()
        app.typeText("Keep")
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForExistence(timeout: 4))
    }
}

extension TerminalPanelUITests {
    func testBrowserAndShellNavigationWithBusyProgramAndPathDrop() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Nested")
        let name = "Sam's notes.txt"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Inside.txt"))
        try Data("file-value\n".utf8).write(to: fixture.directory.appending(path: name))
        let app = fixture.launch(arguments: ["-FolioTestTerminal"])
        defer {
            if app.state == .runningForeground { app.typeKey("q", modifierFlags: .command) }
            if !app.wait(for: .notRunning, timeout: 5) { app.terminate() }
        }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let screen = window.descendants(matching: .any)["terminalScreen"]
        func check(_ text: String) {
            let result = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 6), "终端输出 \(String(describing: screen.value))")
        }
        func run(_ text: String) {
            screen.click()
            app.typeText(text)
            app.typeKey(.return, modifierFlags: [])
        }

        XCTAssertTrue(rows[name].waitForExistence(timeout: 8))
        window.descendants(matching: .any)["paneDirection"].click()
        app.menuItems["新建终端面板"].click()
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        check("$")
        rows["Nested"].doubleClick()
        XCTAssertTrue(rows["Inside.txt"].waitForExistence(timeout: 5))
        run("pwd")
        check("/Nested")
        captureWindow(window, named: "T132 浏览栏进入子目录后终端 pwd")
        run("cd ..")
        XCTAssertTrue(rows[name].waitForExistence(timeout: 5), window.debugDescription)
        screen.click()
        app.typeText("cat ")
        let center = CGVector(dx: 0.5, dy: 0.5)
        rows[name].coordinate(withNormalizedOffset: center).click(
            forDuration: 0.2, thenDragTo: screen.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.5
        )
        check("notes.txt'")
        XCTAssertFalse((screen.value as? String)?.contains("file-value") == true)
        captureWindow(window, named: "T132 终端 cd 返回父目录，拖入文件名只插入转义文本")
        app.typeKey(.return, modifierFlags: [])
        check("file-value")
        // Record what the foreground reader actually receives, independent of terminal echo.
        run("head -n 1 > received.txt")
        let paused = window.staticTexts["terminalLinkStatus"]
        XCTAssertTrue(paused.waitForExistence(timeout: 5))
        rows["Nested"].doubleClick()
        XCTAssertTrue(rows["Inside.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(paused.exists)
        captureWindow(window, named: "T132 前台程序读取输入时仅浏览面板导航")
        run("hello")
        XCTAssertTrue(paused.waitForNonExistence(timeout: 5))
        let input = fixture.directory.appending(path: "received.txt")
        XCTAssertEqual(try Data(contentsOf: input), Data("hello\n".utf8))
        run("touch Created.txt")
        XCTAssertTrue(rows["Created.txt"].waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "Created.txt").path))
        captureWindow(window, named: "T132 空闲后恢复联动，终端创建文件并刷新列表")
    }
}

extension TerminalPanelUITests {
    func testQuitConfirmsRunningShellAndCancelKeepsItAlive() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestTerminal", "--test-quit-confirmation"])
        defer { if app.state != .notRunning { app.terminate() } }
        let window = app.windows.firstMatch
        let pane = window.descendants(matching: .any)["paneDirection"]
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        pane.click()
        let newTerminal = app.menuItems["新建终端面板"]
        XCTAssertTrue(newTerminal.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        newTerminal.click()
        let screen = window.descendants(matching: .any)["terminalScreen"]
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        screen.click()
        app.typeText("folio_test=preserved")
        app.typeKey(.return, modifierFlags: [])
        app.typeKey("q", modifierFlags: .command)
        let confirm = app.buttons["停止并退出"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        app.buttons["取消"].click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        screen.click()
        app.typeText("echo value=$folio_test")
        app.typeKey(.return, modifierFlags: [])
        let result = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "value=preserved")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
    }
}
