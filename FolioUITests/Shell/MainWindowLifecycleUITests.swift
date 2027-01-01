import AppKit
import XCTest

final class MainWindowLifecycleUITests: XCTestCase {
    @MainActor
    func testSystemWindowShortcutHidesReusesAndReopensMainWindow() throws {
        let app = launchBrowser()
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        let windows = mainWindows(in: app)
        let window = windows.firstMatch
        let notes = window.staticTexts["Notes.md"]
        let report = window.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        reverseNameSort(in: app)
        XCTAssertGreaterThan(notes.frame.midY, report.frame.midY)
        let processID = try runningFolioProcessID()

        finder.activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        pressWindowShortcut(in: finder)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "Finder 中按下 ⌥F1 应唤起后台的 Folio")

        pressWindowShortcut(in: app)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5), "前台按下 ⌥F1 应隐藏 Folio")
        finder.activate()
        pressWindowShortcut(in: finder)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "Finder 中按下 ⌥F1 应唤起隐藏的 Folio")
        XCTAssertEqual(windows.count, 1)
        XCTAssertGreaterThan(notes.frame.midY, report.frame.midY)

        window.buttons["_XCUI:MinimizeWindow"].click()
        finder.activate()
        pressWindowShortcut(in: finder)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "最小化后按下 ⌥F1 应激活 Folio")
        XCTAssertTrue(notes.wait(for: \.isHittable, toEqual: true, timeout: 5), "应恢复最小化窗口中的浏览内容")
        XCTAssertEqual(windows.count, 1)
        XCTAssertGreaterThan(notes.frame.midY, report.frame.midY)

        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["About Folio"].click()
        let about = app.dialogs.firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5), "关闭最后一个主窗口后应只剩关于面板")
        XCTAssertTrue(about.exists)
        finder.activate()
        pressWindowShortcut(in: finder)
        XCTAssertTrue(notes.waitForExistence(timeout: 5), "没有主窗口时按下 ⌥F1 应打开新的主窗口")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(try runningFolioProcessID(), processID)
    }

    @MainActor
    func testSystemWindowShortcutFollowsSettingsWhileRunning() {
        let app = launchBrowser()
        XCTAssertTrue(mainWindows(in: app).firstMatch.waitForExistence(timeout: 5))
        app.typeKey(",", modifierFlags: .command)
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.selectSettingsPage("快捷键")
        let toggle = settings.checkBoxes["input.systemWindowVisibility"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? Int, 1)
        XCTAssertFalse(settings.staticTexts["⌥F1 已被占用"].exists, "默认键位应成功注册")
        toggle.click()
        XCTAssertEqual(toggle.value as? Int, 0)
        pressWindowShortcut(in: app)
        XCTAssertFalse(app.wait(for: .runningBackground, timeout: 1), "关闭设置后 ⌥F1 应保留前台窗口")
        toggle.click()
        XCTAssertEqual(toggle.value as? Int, 1)
        pressWindowShortcut(in: app)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5), "重新启用后 ⌥F1 应当场生效")
    }

    @MainActor
    private func pressWindowShortcut(in app: XCUIApplication) {
        app.typeKey(XCUIKeyboardKey.F1, modifierFlags: [.option, .function])
    }

    @MainActor
    func testReactivationAndNewWindowCommandReuseMainWindow() throws {
        let app = launchBrowser()
        let windows = mainWindows(in: app)
        let window = windows.firstMatch
        let notes = window.staticTexts["Notes.md"]
        let report = window.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)

        reverseNameSort(in: app)
        XCTAssertGreaterThan(notes.frame.midY, report.frame.midY)
        let processID = try runningFolioProcessID()

        for _ in 0..<2 {
            app.typeKey("h", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
            try reopenApplication()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            XCTAssertEqual(try runningFolioProcessID(), processID)
            XCTAssertEqual(windows.count, 1)
            XCTAssertGreaterThan(notes.frame.midY, report.frame.midY)
        }

        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["打开主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(windows.count, 1)
        XCTAssertGreaterThan(notes.frame.midY, report.frame.midY)
        attach(window, named: "T006 - 再次激活与打开命令后保留降序")

        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try runningFolioProcessID(), processID)

        try reopenApplication()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertEqual(try runningFolioProcessID(), processID)
        XCTAssertEqual(windows.count, 1)
        XCTAssertTrue(report.exists)
        let ascending = notes.frame.midY < report.frame.midY
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["反转名称排序"].click()
        XCTAssertEqual(notes.frame.midY < report.frame.midY, !ascending)
        attach(window, named: "T006 - 关闭后在原进程重开，显示菜单可反转排序")
    }

    @MainActor
    func testAuxiliaryWindowDoesNotPreventReopeningMainWindow() throws {
        let app = launchBrowser()
        let windows = mainWindows(in: app)
        let window = windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["About Folio"].click()
        let about = app.dialogs.firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        XCTAssertEqual(windows.count, 1)

        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        XCTAssertTrue(about.exists)
        attach(about, named: "T006 - 只保留原生关于面板")

        try reopenApplication()
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertTrue(about.exists)
        XCTAssertEqual(windows.count, 1)

        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(window.staticTexts["Notes.md"].waitForExistence(timeout: 5))
        XCTAssertTrue(about.exists)
        XCTAssertEqual(windows.count, 1)
        attach(window, named: "T006 - 关于面板仍打开时用键盘重开主窗口")
    }

    @MainActor
    func testMultipleWindowsKeepTheirOwnLocationOrderAndSelectionWhenReturningToSingle() {
        let app = launchFolio(location: "album")
        let windows = mainWindows(in: app)
        let root = windows.containing(.staticText, identifier: "Notes.md").firstMatch
        let album = windows.containing(.staticText, identifier: "Project.pdf").firstMatch
        let notes = root.outlineRows.staticTexts["Notes.md"]
        let report = root.outlineRows.staticTexts["Report.pdf"]
        let photo = album.outlineRows.staticTexts["旅行照片.jpg"]
        let project = album.outlineRows.staticTexts["Project.pdf"]
        let mode = app.menuBars.menuItems["允许多个主窗口"]
        func reverseFromMenu() {
            app.menuBars.menuBarItems["View"].click()
            app.menuBars.menuItems["反转名称排序"].click()
        }

        XCTAssertTrue(project.waitForExistence(timeout: 5))
        windows.firstMatch.buttons["sidebar.root"].click()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        report.click()
        app.menuBars.menuBarItems["Folio"].click()
        mode.click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        XCTAssertEqual(windows.count, 2)
        photo.click()
        let projectFirst = project.frame.midY < photo.frame.midY
        reverseFromMenu()
        XCTAssertNotEqual(project.frame.midY < photo.frame.midY, projectFirst)
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)
        attach(album, named: "T076 - 第二窗口画册独立反序")

        app.menuBars.menuBarItems["Folio"].click()
        let guarded = app.menuBars.menuItems["允许多个主窗口（请先关闭其他主窗口）"]
        XCTAssertTrue(guarded.exists)
        XCTAssertFalse(guarded.isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.menuBars.menuBarItems["Window"].click()
        app.menuBars.menuItems["示例文件"].click()
        reverseFromMenu()
        XCTAssertGreaterThan(notes.frame.midY, report.frame.midY)
        XCTAssertNotEqual(project.frame.midY < photo.frame.midY, projectFirst)
        XCTAssertTrue(root.outlineRows.containing(.staticText, identifier: "Report.pdf").firstMatch.isSelected)
        attach(root, named: "T076 - 返回第一窗口后系统菜单反转示例文件排序")

        root.buttons["_XCUI:CloseWindow"].click()
        XCTAssertTrue(root.waitForNonExistence(timeout: 5))
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["About Folio"].click()
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["Folio"].click()
        XCTAssertTrue(mode.isEnabled)
        mode.click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(windows.count, 1)
        XCTAssertTrue(photo.exists)
        XCTAssertNotEqual(project.frame.midY < photo.frame.midY, projectFirst)
        XCTAssertTrue(album.outlineRows.containing(.staticText, identifier: "旅行照片.jpg").firstMatch.isSelected)
        attach(album, named: "T076 - 关于面板未阻止恢复单窗口，画册保持反序与选区")
    }

    @MainActor
    private func launchBrowser() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"]
        app.launch()
        return app
    }

    @MainActor
    private func mainWindows(in app: XCUIApplication) -> XCUIElementQuery {
        app.windows.containing(.button, identifier: "toggleSplitPane")
    }

    private var folioAppURL: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Folio.app")
    }

    private func reopenApplication() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", folioAppURL.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    @MainActor
    private func runningFolioProcessID() throws -> pid_t {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "cn.bixlab.Folio")
        let folio = applications.first { $0.bundleURL?.path == folioAppURL.path }
        return try XCTUnwrap(folio).processIdentifier
    }

    @MainActor
    private func attach(_ window: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "\(name)（\(Int(window.frame.width)) × \(Int(window.frame.height)) pt）"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
