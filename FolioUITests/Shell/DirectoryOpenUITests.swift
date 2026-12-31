import AppKit
import XCTest

@MainActor
final class DirectoryOpenUITests: XCTestCase {
    private var bundle: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "Folio.app")
    }

    private func tabs(in window: XCUIElement) -> XCUIElementQuery {
        window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
    }

    private func diagnostics(_ app: XCUIApplication) -> String {
        let paths = app.buttons.matching(identifier: "editPath").allElementsBoundByIndex.map { $0.value ?? "?" }
        return "state=\(app.state.rawValue) windows=\(app.windows.count) paths=\(paths)"
    }

    func testColdOpenUsesOneTabAndPreservesRestoredDirectory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let folder = fixture.directory.appending(path: "文件 夹")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Inside.txt"))
        try Data().write(to: fixture.directory.appending(path: "Outside.txt"))

        let app = XCUIApplication()
        defer { app.terminate() }
        let windows = app.windows.containing(.button, identifier: "newLocationTab")
        let window = windows.firstMatch
        app.launchEnvironment["FOLIO_TEST_DATA_DIR"] = fixture.data.path
        // Match the launch arguments supplied by folio.sh. The sandboxed test
        // runner cannot pass launch arguments to a cold app via /usr/bin/open.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.open(folder)
        XCTAssertTrue(window.outlineRows.staticTexts["Inside.txt"].waitForExistence(timeout: 8), "First open \(diagnostics(app))")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.data.appending(path: "library-id").path),
                      "The external launch did not use the test library")
        XCTAssertEqual(windows.count, 1, "Cold windows \(diagnostics(app))")
        XCTAssertEqual(tabs(in: window).count, 1, "Cold tabs \(diagnostics(app))")
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 8), "Cold quit failed")

        app.open(fixture.directory)
        XCTAssertTrue(window.outlineRows.staticTexts["Outside.txt"].waitForExistence(timeout: 8), "Restore \(diagnostics(app))")
        XCTAssertEqual(windows.count, 1, "Restored windows \(diagnostics(app))")
        XCTAssertEqual(tabs(in: window).count, 2, "Restored tabs \(diagnostics(app))")
        tabs(in: window).element(boundBy: 0).click()
        XCTAssertTrue(window.outlineRows.staticTexts["Inside.txt"].waitForExistence(timeout: 5))
    }

    func testCommandOpensInActiveWindowAndReopensAfterLastWindowCloses() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let files = FileManager.default
        let applications = fixture.root.appending(path: "Applications")
        try files.createDirectory(at: applications, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: applications.appending(path: "Folio.app"), withDestinationURL: bundle)
        let folder = fixture.directory.appending(path: "资料 #1")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: fixture.directory.appending(path: "link"), withDestinationURL: folder)
        try Data().write(to: fixture.directory.appending(path: "Start.txt"))
        try Data().write(to: folder.appending(path: "Selected.txt"))
        func invoke(_ arguments: String...) throws {
            let command = Process()
            command.executableURL = URL(filePath: "/bin/bash")
            command.currentDirectoryURL = fixture.directory
            command.environment = ["HOME": fixture.root.path]
            command.arguments = [bundle.appending(path: "Contents/Resources/folio.sh").path] + arguments
            try command.run()
            command.waitUntilExit()
            XCTAssertEqual(command.terminationStatus, 0)
        }

        let app = fixture.launch()
        defer { app.terminate() }
        let windows = app.windows.containing(.button, identifier: "newLocationTab")
        let window = windows.firstMatch
        let start = window.outlineRows.staticTexts["Start.txt"]
        XCTAssertTrue(start.waitForExistence(timeout: 8), "Missing start \(diagnostics(app))")
        let running = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "cn.bixlab.Folio")
            .first { $0.bundleURL?.path == bundle.path })
        start.click()
        try invoke()
        try invoke(".")
        try invoke(folder.lastPathComponent)
        let selected = window.outlineRows.staticTexts["Selected.txt"]
        XCTAssertTrue(selected.waitForExistence(timeout: 8), "Command \(diagnostics(app))")
        XCTAssertEqual(windows.count, 1, "Warm windows \(diagnostics(app))")
        XCTAssertEqual(tabs(in: window).count, 2, "Warm tabs \(diagnostics(app))")
        selected.click()
        app.typeKey("h", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5), "Cannot hide")
        try invoke("link")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "Not activated")
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Selected.txt").firstMatch.isSelected)
        XCTAssertEqual(tabs(in: window).count, 2)
        window.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        try invoke(fixture.directory.path)
        XCTAssertTrue(start.waitForExistence(timeout: 8), "Reopen \(diagnostics(app))")
        XCTAssertEqual(windows.count, 1, "Reopen windows \(diagnostics(app))")
        XCTAssertEqual(tabs(in: window).count, 3, "Reopen tabs \(diagnostics(app))")
        XCTAssertFalse(running.isTerminated)
        tabs(in: window).element(boundBy: 0).click()
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Start.txt").firstMatch
            .wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    func testExternalDirectoryUsesActivePaneOfMostRecentWindow() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let folder = fixture.directory.appending(path: "Target")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Inside.txt"))
        try Data().write(to: fixture.directory.appending(path: "Start.txt"))
        let app = fixture.launch()
        defer { app.terminate() }
        let windows = app.windows.containing(.button, identifier: "newLocationTab")
        let front = windows.firstMatch
        XCTAssertTrue(front.outlineRows.staticTexts["Start.txt"].waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(windows.element(boundBy: 1).waitForExistence(timeout: 5))
        front.buttons["toggleSplitPane"].click()
        let rows = front.outlineRows.staticTexts.matching(identifier: "Start.txt")
        let right = rows.element(boundBy: 1)
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        right.click()

        let command = Process()
        command.executableURL = URL(filePath: "/usr/bin/open")
        command.arguments = ["-a", bundle.path, folder.path]
        try command.run()
        command.waitUntilExit()
        XCTAssertEqual(command.terminationStatus, 0)
        let inside = front.outlineRows.staticTexts["Inside.txt"]
        XCTAssertTrue(inside.waitForExistence(timeout: 6), "Multi \(diagnostics(app))")
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(tabs(in: front).count, 3)
        XCTAssertEqual(tabs(in: windows.element(boundBy: 1)).count, 1)
        XCTAssertGreaterThan(inside.frame.midX, rows.firstMatch.frame.midX)
    }
}
