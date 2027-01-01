import AppKit
import XCTest

@MainActor
final class TerminalPanelUITests: XCTestCase {
    private func terminal(containing text: String, in window: XCUIElement) -> XCUIElement {
        let matches = NSPredicate(format: "identifier == 'terminalScreen' AND value CONTAINS %@", text)
        return window.textViews.matching(matches).firstMatch
    }

    // Accessibility exposes each display row separately, including wrapped paths.
    private func checkWrappedPath(_ text: String, on screen: XCUIElement, line: UInt = #line) {
        let match = NSPredicate { _, _ in
            (screen.value as? String ?? "").replacingOccurrences(of: "\n", with: "").contains(text)
        }
        let expected = XCTNSPredicateExpectation(predicate: match, object: screen)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed,
                       "期望 \(text)，终端输出 \(String(describing: screen.value))", line: line)
    }

    func testInputPasteSwitchCollapseAndEndASeparateShell() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        let app = fixture.launch()
        defer {
            if app.state == .runningForeground { quitFolio(in: app) }
            if !app.wait(for: .notRunning, timeout: 5) { app.terminate() }
        }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Keep.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()

        let screen = window.descendants(matching: .any)["terminalScreen"]
        func check(_ text: String) {
            let result = terminal(containing: text, in: window)
            XCTAssertTrue(result.waitForExistence(timeout: 5), "终端输出 \(String(describing: screen.value))")
            XCTAssertFalse(window.staticTexts["filterQuery"].exists, "终端输入触发文件过滤")
            XCTAssertTrue(row.exists, "列表丢失文件行，终端输出 \(text)")
        }

        window.buttons["toggleTerminal"].click()
        XCTAssertTrue(screen.waitForExistence(timeout: 5), window.debugDescription)
        screen.click()
        // Split the marker so the echoed input cannot satisfy the output check.
        app.typeText("echo fir''st")
        app.typeKey(.return, modifierFlags: [])
        check("first")
        let board = NSPasteboard.general
        board.clearContents()
        XCTAssertTrue(board.setString("echo 中''文", forType: .string))
        app.typeKey("v", modifierFlags: .command)
        app.typeKey(.return, modifierFlags: [])
        check("中文")
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertFalse(app.textFields["commandQuery"].exists, "终端输入触发了命令中心")
        captureWindow(window, named: "T131 终端输入与粘贴，文件列表未过滤")

        window.buttons["newTerminal"].click()
        screen.click()
        app.typeText("echo sec''ond")
        app.typeKey(.return, modifierFlags: [])
        check("second")
        XCTAssertFalse((screen.value as? String)?.contains("first") == true, "新会话保留了原标签输入")
        window.buttons["terminalTab-1"].click()
        check("first")
        window.buttons["closeTerminal-1"].click()
        XCTAssertFalse(window.buttons["terminalTab-1"].exists, "关闭后标签仍在")
        check("second")
        captureWindow(window, named: "T131 仅结束第一个会话")
        window.buttons["collapseTerminal"].click()
        XCTAssertTrue(screen.waitForNonExistence(timeout: 4), "面板仍然可见")
        window.buttons["toggleTerminal"].click()
        check("second")
        screen.click()
        app.typeText("echo BEGIN-$PWD-END")
        app.typeKey(.return, modifierFlags: [])
        checkWrappedPath("BEGIN-\(fixture.directory.path)-END", on: screen)
        captureWindow(window, named: "T131 展开第二个会话，原输出与工作目录仍在")
        row.click()
        app.typeText("Keep")
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForExistence(timeout: 4), "列表未接收键盘输入 \(window.debugDescription)")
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
        let app = fixture.launch()
        defer {
            if app.state == .runningForeground { quitFolio(in: app) }
            if !app.wait(for: .notRunning, timeout: 5) { app.terminate() }
        }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let screen = window.descendants(matching: .any)["terminalScreen"]
        func check(_ text: String) {
            let result = terminal(containing: text, in: window)
            XCTAssertTrue(result.waitForExistence(timeout: 6), "终端输出 \(String(describing: screen.value))")
        }
        func run(_ text: String) {
            screen.click()
            app.typeText(text)
            app.typeKey(.return, modifierFlags: [])
        }

        XCTAssertTrue(rows[name].waitForExistence(timeout: 8))
        window.buttons["toggleTerminal"].click()
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        run("echo REA''DY")
        check("READY")
        rows["Nested"].doubleClick()
        XCTAssertTrue(rows["Inside.txt"].waitForExistence(timeout: 5))
        run("echo BEGIN-$PWD-END")
        checkWrappedPath("BEGIN-\(folder.path)-END", on: screen)
        captureWindow(window, named: "T132 浏览栏进入子目录后终端工作目录")
        run("cd ..")
        XCTAssertTrue(rows[name].waitForExistence(timeout: 5), window.debugDescription)
        screen.click()
        app.typeText("cat ")
        let center = CGVector(dx: 0.5, dy: 0.5)
        rows[name].coordinate(withNormalizedOffset: center).click(
            forDuration: 0.2, thenDragTo: screen.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.5
        )
        checkWrappedPath("cat '\(fixture.directory.path)/Sam'\\''s notes.txt'", on: screen)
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
        let app = fixture.launch(arguments: ["--test-quit-confirmation"])
        defer { if app.state != .notRunning { app.terminate() } }
        let window = app.windows.firstMatch
        let newTerminal = window.buttons["toggleTerminal"]
        XCTAssertTrue(newTerminal.waitForExistence(timeout: 8))
        XCTAssertTrue(newTerminal.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        newTerminal.click()
        let screen = window.descendants(matching: .any)["terminalScreen"]
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        screen.click()
        app.typeText("folio_test=preserved")
        app.typeKey(.return, modifierFlags: [])
        quitFolio(in: app)
        let confirm = app.buttons["停止并退出"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "未显示确认退出窗口")
        app.buttons["取消"].click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        screen.click()
        app.typeText("echo value=$folio_test")
        app.typeKey(.return, modifierFlags: [])
        let result = terminal(containing: "value=preserved", in: window)
        XCTAssertTrue(result.waitForExistence(timeout: 5), "取消退出后输出 \(String(describing: screen.value))")
        quitFolio(in: app)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "未显示确认退出窗口")
        confirm.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 8))
    }
}

extension TerminalPanelUITests {
    func testDockFillsTheWindowThroughoutHeightDrags() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes", "-FolioTestDockDrag"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let jobs = window.buttons["jobStatus"]
        let terminal = window.buttons["toggleTerminal"]
        let screen = window.descendants(matching: .any)["terminalScreen"]
        let result = fixture.data.appending(path: "dock-drag.json")

        struct Edges: Decodable {
            let filesTop: CGFloat
            let dockBottom: CGFloat
            let divider: CGFloat
        }

        func drag(_ distance: CGFloat, mode: String, capture: Bool = false) throws {
            let divider = try XCTUnwrap(window.splitters.allElementsBoundByIndex.first { $0.frame.width > $0.frame.height })
            let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5))
            let statusY = jobs.frame.midY
            try? FileManager.default.removeItem(at: result)
            let timer = capture ? Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in
                MainActor.assumeIsolated {
                    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                    shot.name = "后台任务 Dock 调高，鼠标尚未松开"
                    shot.lifetime = .keepAlways
                    XCTContext.runActivity(named: "拖动过程") { $0.add(shot) }
                }
            } : nil
            defer { timer?.invalidate() }
            start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.9)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                FileManager.default.fileExists(atPath: result.path)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 3), .completed, mode)
            let samples = try JSONDecoder().decode([Edges].self, from: Data(contentsOf: result))
            let before = try XCTUnwrap(samples.first)
            let after = try XCTUnwrap(samples.last)
            let held = samples.dropFirst().dropLast()
            let direction: CGFloat = distance > 0 ? 1 : -1
            let traveled = held.map { ($0.divider - before.divider) * direction }.max() ?? 0
            XCTAssertGreaterThan(traveled, 20, "\(mode) 按住时分隔线应移动")
            let topDrift = samples.map { abs($0.filesTop - before.filesTop) }.max() ?? 0
            let bottomDrift = samples.map { abs($0.dockBottom - before.dockBottom) }.max() ?? 0
            XCTAssertLessThanOrEqual(topDrift, 2, "\(mode) 文件区顶部应保持原位")
            XCTAssertLessThanOrEqual(bottomDrift, 2, "\(mode) Dock 底部应保持原位")
            XCTAssertEqual(jobs.frame.midY, statusY, accuracy: 2, "\(mode) 状态栏位置应保持原位")
            XCTAssertEqual(after.divider, try XCTUnwrap(held.last).divider, accuracy: 2, "\(mode) 松手后保留高度")
        }

        XCTAssertTrue(window.outlineRows.staticTexts["Keep.txt"].waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["重置窗口大小"].click()
        jobs.click()
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        try drag(60, mode: "仅后台任务，向上", capture: true)
        try drag(-60, mode: "仅后台任务，向下")

        terminal.click()
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        try drag(60, mode: "终端与后台任务")
        jobs.click()
        XCTAssertTrue(window.jobDock.waitForNonExistence(timeout: 5))
        try drag(-60, mode: "仅终端")
    }

    func testJobsShareTheDockAndRememberTheDraggedSplit() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let jobs = window.buttons["jobStatus"]
        let dock = window.jobDock
        let screen = window.descendants(matching: .any)["terminalScreen"]
        let divider = window.descendants(matching: .any)["bottomPanelDivider"]
        XCTAssertTrue(window.outlineRows.staticTexts["Keep.txt"].waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["重置窗口大小"].click()
        jobs.click()
        XCTAssertTrue(dock.waitForExistence(timeout: 5), window.debugDescription)
        let full = dock.frame
        XCTAssertGreaterThan(full.width, 450)
        window.buttons["toggleTerminal"].click()
        XCTAssertTrue(divider.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(screen.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(dock.frame.width, full.width / 2, accuracy: 3)
        XCTAssertLessThan(screen.frame.midX, dock.frame.minX)
        screen.click()
        app.typeText("echo do''ck-ready")
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: full.width * 0.1, dy: 0)))
        let resized = dock.frame.width
        XCTAssertEqual(resized, full.width * 0.4, accuracy: 10)
        captureWindow(window, named: "终端与后台任务共用底部 Dock")
        window.buttons["collapseJobs"].click()
        XCTAssertTrue(dock.waitForNonExistence(timeout: 4), window.debugDescription)
        XCTAssertGreaterThan(screen.frame.width, full.width - 30)
        screen.click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(terminal(containing: "dock-ready", in: window).waitForExistence(timeout: 5), "终端输入未保留 \(String(describing: screen.value))")
        jobs.click()
        XCTAssertTrue(dock.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertEqual(dock.frame.width, resized, accuracy: 3)
        window.buttons["collapseTerminal"].click()
        XCTAssertTrue(screen.waitForNonExistence(timeout: 4), window.debugDescription)
        XCTAssertEqual(dock.frame.width, full.width, accuracy: 3)
        jobs.click()
        XCTAssertTrue(dock.waitForNonExistence(timeout: 4), window.debugDescription)
        app.typeKey("`", modifierFlags: .control)
        XCTAssertTrue(screen.waitForExistence(timeout: 5), window.debugDescription)
        jobs.click()
        XCTAssertTrue(divider.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertEqual(dock.frame.width, resized, accuracy: 3)
        divider.doubleClick()
        XCTAssertEqual(dock.frame.width, full.width / 2, accuracy: 3)
        resizeWindow(window, toWidth: 520)
        defer { resizeWindow(window, toWidth: 720) }
        XCTAssertTrue(window.buttons["collapseJobs"].wait(for: \.isHittable, toEqual: true, timeout: 4), "窄窗无法收起任务 " + window.debugDescription)
        XCTAssertTrue(window.buttons["collapseTerminal"].wait(for: \.isHittable, toEqual: true, timeout: 4), "窄窗无法收起终端 " + window.debugDescription)
        window.buttons["closeTerminal-1"].click()
        XCTAssertTrue(screen.waitForNonExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(divider.waitForNonExistence(timeout: 4), "最后的终端已关闭，分隔线仍在")
        XCTAssertTrue(dock.staticTexts["暂无后台任务"].waitForExistence(timeout: 4), "关闭终端后任务面板不可用 " + window.debugDescription)
    }

    func testWindowPanelResizesAcrossSplitsAndTogglesFromShell() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let toggle = window.buttons["toggleTerminal"]
        let screen = window.descendants(matching: .any)["terminalScreen"]
        let first = window.buttons["terminalTab-1"]
        let second = window.buttons["terminalTab-2"]
        XCTAssertTrue(window.outlineRows.staticTexts["Keep.txt"].waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["重置窗口大小"].click()
        XCTAssertEqual(window.buttons.matching(identifier: "toggleTerminal").count, 1)
        app.typeKey("`", modifierFlags: .control)
        XCTAssertTrue(first.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        app.typeText("echo rea''dy")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(terminal(containing: "ready", in: window).waitForExistence(timeout: 5))
        app.typeKey("`", modifierFlags: [.control, .shift])
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertFalse((screen.value as? String)?.contains("ready") == true)
        app.typeKey("`", modifierFlags: .control)
        XCTAssertTrue(screen.waitForNonExistence(timeout: 5))
        app.typeText("Keep")
        let filter = window.staticTexts["filterQuery"]
        XCTAssertTrue(filter.waitForExistence(timeout: 4), "收起后焦点没有回到文件列表")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(filter.waitForNonExistence(timeout: 4))
        let split = window.buttons["toggleSplitPane"]
        XCTAssertTrue(split.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        split.click()
        let divider = window.descendants(matching: .any)["paneDivider"]
        XCTAssertTrue(divider.waitForExistence(timeout: 5))
        toggle.click()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(first.exists)
        XCTAssertEqual(window.buttons.matching(identifier: "toggleTerminal").count, 1)
        XCTAssertLessThan(screen.frame.minX, divider.frame.midX)
        XCTAssertGreaterThan(screen.frame.maxX, divider.frame.midX)
        XCTAssertGreaterThan(toggle.frame.midY, screen.frame.maxY)
        let height = screen.frame.height
        let total = screen.frame.maxY - divider.frame.minY + 4
        let panelHeight = total - divider.frame.height
        XCTAssertEqual(panelHeight, total / 3, accuracy: 12, "初次展开约占文件区三分之一")
        let horizontal = try XCTUnwrap(window.splitters.allElementsBoundByIndex.first { $0.frame.width > $0.frame.height })
        let handle = horizontal.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5))
        // AppKit can consume part of the first drag while tracking the thin divider.
        for _ in 0..<2 where screen.frame.height <= height + 20 {
            handle.click(forDuration: 0.2, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: -60)))
        }
        let resized = screen.frame.height
        XCTAssertGreaterThan(resized, height + 20, "拖动分隔线后终端应增高")
        toggle.click()
        XCTAssertTrue(screen.waitForNonExistence(timeout: 4), "面板仍然可见")
        toggle.click()
        XCTAssertTrue(second.waitForExistence(timeout: 4))
        XCTAssertEqual(screen.frame.height, resized, accuracy: 5, "面板再次展开应保留调整后的高度")
        resizeWindow(window, toWidth: 520)
        XCTAssertTrue(toggle.isHittable && second.exists)
        XCTAssertEqual(window.buttons.matching(identifier: "toggleTerminal").count, 1)
        resizeWindow(window, toWidth: 720)
        XCTAssertEqual(screen.frame.height, resized, accuracy: 5, "切换窄窗口后应保留调整的面板高度")
        window.buttons["closeTerminal-2"].click()
        XCTAssertTrue(first.exists)
        XCTAssertTrue((screen.value as? String)?.contains("ready") == true)
        window.buttons["closeTerminal-1"].click()
        XCTAssertTrue(screen.waitForNonExistence(timeout: 4), "面板仍然可见")
        XCTAssertTrue(divider.exists && toggle.isEnabled)
        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(toggle.waitForExistence(timeout: 7))
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertFalse(screen.exists)
        toggle.click()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(screen.frame.height, resized, accuracy: 5, "窗口重开后应保留调整的面板高度")
    }
}

extension TerminalPanelUITests {
    func testTerminalFollowsWindowAcrossSpacesAndClosesWithIt() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        let app = fixture.launch(arguments: ["--test-quit-confirmation"])
        defer { if app.state != .notRunning { app.terminate() } }
        let windows = app.windows.containing(.button, identifier: "toggleSplitPane")
        let front = windows.element(boundBy: 0)
        let file = front.outlineRows.staticTexts["Keep.txt"]
        let toggle = front.buttons["toggleTerminal"]
        let screen = front.descendants(matching: .any)["terminalScreen"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        toggle.click()
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        screen.click()
        app.typeText("echo first-''window")
        app.typeKey(.return, modifierFlags: [])
        let original = terminal(containing: "first-window", in: front)
        XCTAssertTrue(original.waitForExistence(timeout: 5), String(describing: screen.value))
        file.click() // Browser menu commands are disabled while the terminal has focus.
        createSpace("Studio", in: app)
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        XCTAssertTrue(original.exists, "会话未保留，第 \(#line) 行")
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        let back = windows.element(boundBy: 1)
        XCTAssertTrue(back.waitForExistence(timeout: 7), "第二个窗口未打开")
        XCTAssertTrue(file.waitForExistence(timeout: 7), "窗口未恢复文件列表，第 \(#line) 行")
        XCTAssertFalse(screen.exists, "新窗口已显示终端 \(front.debugDescription)")
        toggle.click()
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        let secondScreen = try XCTUnwrap(screen.value as? String)
        XCTAssertFalse(secondScreen.contains("first-window"), "新会话显示第一窗口输出 \(secondScreen)")
        XCTAssertTrue((back.descendants(matching: .any)["terminalScreen"].value as? String)?.contains("first-window") == true)
        front.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5), "第二个窗口未关闭")
        XCTAssertTrue(original.exists, "会话未保留，第 \(#line) 行")
        front.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(front.waitForNonExistence(timeout: 5), "最后的窗口未关闭")
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(file.waitForExistence(timeout: 7), "窗口未恢复文件列表，第 \(#line) 行")
        XCTAssertFalse(screen.exists, "重新打开窗口后终端未收起 \(front.debugDescription)")
        quitFolio(in: app)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 7), "窗口关闭后仍提示退出确认")
    }
}
