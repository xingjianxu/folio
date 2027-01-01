import AppKit
import XCTest

@MainActor
final class RecentFilesUITests: XCTestCase {
    private func prepare(_ fixture: LiveBrowserFixture) throws -> [URL] {
        try fixture.start()
        let folder = fixture.root.appending(path: "Other")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: fixture.directory.appending(path: "Start.txt"))
        let urls = (0..<6).map { folder.appending(path: "Recent-\(UUID().uuidString.prefix(6))-\($0).txt") }
        let today = Calendar.current.startOfDay(for: .now)
        var entries: [[String: Any]] = []
        for (i, url) in urls.enumerated() {
            try Data("Recent file \(i)".utf8).write(to: url)
            let date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -[0, 1, 2, 3, 5, 10][i], to: today))
            entries.append(["url": url.absoluteString, "opened": date.timeIntervalSinceReferenceDate])
        }
        try JSONSerialization.data(withJSONObject: entries).write(to: fixture.data.appending(path: "recent-files.json"))
        return urls
    }

    func testSidebarReservesRowsAndReusesThemBeforeRefresh() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let urls = try prepare(fixture)
        let pause = fixture.data.appending(path: "pause-recent-files")
        try Data().write(to: pause)
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let section = window.buttons["sidebar.section.recentFiles"]
        let all = window.buttons["sidebar.recentFiles.all"]
        let fifth = window.buttons["sidebar.recentFile." + urls[4].lastPathComponent]
        XCTAssertTrue(window.outlineRows.staticTexts["Start.txt"].waitForExistence(timeout: 8))
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        XCTAssertFalse(fifth.exists)
        let height = all.frame.minY - section.frame.minY
        try FileManager.default.removeItem(at: pause)
        XCTAssertTrue(fifth.waitForExistence(timeout: 5))
        XCTAssertEqual(all.frame.minY - section.frame.minY, height, accuracy: 1)

        try Data().write(to: pause)
        window.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1.4) // Exceed the shared query's grace period.
        for url in urls.dropFirst(2) { try FileManager.default.removeItem(at: url) }
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        reopen.arguments = ["-a", Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "Folio.app").path]
        try reopen.run()
        reopen.waitUntilExit()
        XCTAssertEqual(reopen.terminationStatus, 0)
        XCTAssertTrue(fifth.waitForExistence(timeout: 6))
        XCTAssertEqual(all.frame.minY - section.frame.minY, height, accuracy: 1)
        try FileManager.default.removeItem(at: pause)
        XCTAssertTrue(fifth.waitForNonExistence(timeout: 5))
        XCTAssertTrue(window.buttons["sidebar.recentFile." + urls[1].lastPathComponent].exists)
        XCTAssertLessThan(all.frame.minY - section.frame.minY, height)

        try Data().write(to: pause)
        resizeWindow(window, toWidth: 520)
        defer { resizeWindow(window, toWidth: 720) }
        window.buttons["floatingSidebar"].click()
        XCTAssertTrue(app.popovers.buttons["sidebar.recentFile." + urls[1].lastPathComponent].waitForExistence(timeout: 5))
        XCTAssertFalse(app.popovers.buttons["sidebar.recentFile." + urls[4].lastPathComponent].exists)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testSidebarShortcutRevealsOriginalAndOmitsRevealMenuItem() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let url = try XCTUnwrap(prepare(fixture).first)
        try Data().write(to: url.deletingLastPathComponent().appending(path: "Neighbor.txt"))
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let rows = window.outlineRows
        let shortcut = window.buttons["sidebar.recentFile." + url.lastPathComponent]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 8))
        shortcut.rightClick()
        XCTAssertTrue(app.menuItems["打开"].exists)
        XCTAssertTrue(app.menuItems["打开方式…"].exists)
        XCTAssertFalse(app.menuItems["前往原位置"].exists)
        app.menuItems["复制路径"].click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), url.path)
        XCTAssertTrue(rows.staticTexts["Start.txt"].exists)

        shortcut.click()
        XCTAssertTrue(rows.staticTexts["Neighbor.txt"].waitForExistence(timeout: 6))
        let row = rows.containing(.staticText, identifier: url.lastPathComponent).firstMatch
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(rows.staticTexts["Start.txt"].waitForExistence(timeout: 5))
    }

    func testSidebarShortcutsGroupsFilterAndReveal() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let names = try prepare(fixture).map(\.lastPathComponent)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let rows = window.outlineRows
        let first = window.buttons["sidebar.recentFile." + names[0]]
        XCTAssertTrue(first.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertTrue(window.buttons["sidebar.recentFile." + names[4]].exists)
        XCTAssertFalse(window.buttons["sidebar.recentFile." + names[5]].exists)
        let section = window.buttons["sidebar.section.recentFiles"]
        section.click()
        XCTAssertTrue(first.waitForNonExistence(timeout: 4))
        section.click()
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        window.buttons["sidebar.recentFiles.all"].click()
        let firstRow = rows.containing(.staticText, identifier: names[0]).firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(rows.staticTexts[names[5]].exists)
        XCTAssertTrue(window.fileHeader("访问时间").exists)
        XCTAssertFalse(window.fileHeader("上次打开").exists)
        XCTAssertFalse(window.fileHeader("所在文件夹").exists)
        window.fileHeader("名称").rightClick()
        window.menuItems["所在文件夹"].click()
        XCTAssertTrue(window.fileHeader("所在文件夹").waitForExistence(timeout: 3))
        XCTAssertTrue(firstRow.staticTexts["Other"].exists)
        window.fileHeader("名称").rightClick()
        window.menuItems["所在文件夹"].click()
        XCTAssertTrue(window.fileHeader("所在文件夹").waitForNonExistence(timeout: 3))
        XCTAssertFalse(firstRow.staticTexts["Other"].exists)
        let today = window.buttons["groupToggle.text:recentFiles/text:今天"]
        today.click()
        XCTAssertTrue(firstRow.waitForNonExistence(timeout: 4))
        today.click()
        XCTAssertTrue(firstRow.waitForExistence(timeout: 4))
        firstRow.staticTexts[names[0]].click()
        app.typeText(String(names[0].dropLast(4)))
        XCTAssertTrue(rows.staticTexts[names[5]].waitForNonExistence(timeout: 4))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rows.staticTexts[names[5]].waitForExistence(timeout: 4))
        firstRow.staticTexts[names[0]].rightClick()
        XCTAssertTrue(app.menuItems["打开方式"].exists)
        app.menuItems["复制路径"].click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string),
                       fixture.root.appending(path: "Other").appending(path: names[0]).path)
        firstRow.staticTexts[names[0]].rightClick()
        app.menuItems["前往原位置"].click()
        XCTAssertTrue(today.waitForNonExistence(timeout: 4))
        XCTAssertTrue(firstRow.wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(window.fileHeader("访问时间").waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertFalse(window.fileHeader("所在文件夹").exists)
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(rows.staticTexts["Start.txt"].waitForExistence(timeout: 5))
    }

    func testViewAllQuickLookAndOpenRealFile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let url = try XCTUnwrap(prepare(fixture).last)
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Start.txt"].waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 520)
        defer { resizeWindow(window, toWidth: 720) }
        window.buttons["floatingSidebar"].click()
        let all = app.popovers.buttons["sidebar.recentFiles.all"]
        XCTAssertTrue(all.waitForExistence(timeout: 5), app.debugDescription)
        all.click()
        let file = window.outlineRows.staticTexts[url.lastPathComponent]
        XCTAssertTrue(file.waitForExistence(timeout: 6))
        if app.popovers.firstMatch.exists { app.typeKey(.escape, modifierFlags: []) }
        file.click()
        app.typeKey(.space, modifierFlags: [])
        let panel = app.windows["Quick Look"]
        XCTAssertTrue(panel.staticTexts[url.lastPathComponent].waitForExistence(timeout: 6), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        try checkOpen(file, url: url, app: app)
    }

    func testArchiveShortcutSurvivesLocationChangeAndViewAllLeavesArchive() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let url = fixture.root.appending(path: "Sample.zip")
        try Data("recent".utf8).write(to: fixture.root.appending(path: "Member.txt"))
        let zip = Process()
        zip.currentDirectoryURL = fixture.root
        zip.executableURL = URL(filePath: "/usr/bin/zip")
        zip.arguments = ["-q", "Sample.zip", "Member.txt"]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        let entry: [String: Any] = ["url": url.absoluteString, "opened": Date.now.timeIntervalSinceReferenceDate]
        try JSONSerialization.data(withJSONObject: [entry]).write(to: fixture.data.appending(path: "recent-files.json"))
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let shortcut = window.buttons["sidebar.recentFile.Sample.zip"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 8))
        shortcut.doubleClick()
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Member.txt"].waitForExistence(timeout: 6), window.debugDescription)
        window.buttons["sidebar.recentFiles.all"].click()
        XCTAssertTrue(rows["Sample.zip"].waitForExistence(timeout: 5))
        XCTAssertFalse(rows["Member.txt"].exists)
    }

    func testSidebarRetryAndDoubleClick() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let url = try XCTUnwrap(prepare(fixture).first)
        let records = fixture.data.appending(path: "recent-files.json")
        let valid = try Data(contentsOf: records)
        try Data("invalid".utf8).write(to: records)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let retry = window.buttons["读取失败，重试"]
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        try valid.write(to: records, options: .atomic)
        retry.click()
        let shortcut = window.buttons["sidebar.recentFile." + url.lastPathComponent]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 6))
        try checkOpen(shortcut, url: url, app: app)
    }

    private func checkOpen(_ file: XCUIElement, url: URL, app: XCUIApplication) throws {
        let handler = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: url))
        let editor = XCUIApplication(bundleIdentifier: try XCTUnwrap(Bundle(url: handler)?.bundleIdentifier))
        let document = editor.windows.matching(NSPredicate(format: "title CONTAINS %@", url.lastPathComponent)).firstMatch
        file.doubleClick()
        XCTAssertTrue(document.waitForExistence(timeout: 10), app.debugDescription)
        document.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(document.waitForNonExistence(timeout: 5))
        app.activate()
    }
}
