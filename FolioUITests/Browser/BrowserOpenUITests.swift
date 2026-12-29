import AppKit
import XCTest

final class BrowserOpenUITests: XCTestCase {
    @MainActor
    func testFirstDoubleClickEntersPhotosLibraryDirectory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let library = fixture.directory.appending(path: "Photos Library.photoslibrary")
        try FileManager.default.createDirectory(at: library.appending(path: "originals"), withIntermediateDirectories: true)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let rows = app.windows.firstMatch.outlineRows.staticTexts
        let name = rows[library.lastPathComponent]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.doubleClick()
        XCTAssertTrue(rows["originals"].waitForExistence(timeout: 5), app.windows.firstMatch.debugDescription)
        XCTAssertFalse(name.exists)
    }

    @MainActor
    func testDoubleClickLaunchesApplicationWithoutEnteringBundle() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let url = URL(filePath: "/System/Applications/Calculator.app")
        let calculator = XCUIApplication(bundleIdentifier: try XCTUnwrap(Bundle(url: url)?.bundleIdentifier))
        let wasRunning = calculator.state != .notRunning
        defer { if !wasRunning && calculator.state != .notRunning { calculator.terminate() } }
        try fixture.start(initialDirectory: url.deletingLastPathComponent())
        let app = fixture.launch()
        defer { app.terminate() }
        let row = app.windows.firstMatch.outlineRows.containing(.staticText, identifier: url.lastPathComponent).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.staticTexts["应用程序"].exists)
        row.staticTexts[url.lastPathComponent].doubleClick()
        XCTAssertTrue(calculator.wait(for: .runningForeground, timeout: 10))
        app.activate()
        XCTAssertTrue(row.exists)
        XCTAssertFalse(app.windows.firstMatch.outlineRows.staticTexts["Contents"].exists)
    }

    @MainActor
    func testCommandDownOpensTextWithSystemApplicationAndOffersItAgain() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let name = "Folio-\(UUID().uuidString.prefix(8)).txt"
        let url = fixture.directory.appending(path: name)
        try Data("Folio open fixture".utf8).write(to: url)
        let application = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: url))
        let editor = XCUIApplication(bundleIdentifier: try XCTUnwrap(Bundle(url: application)?.bundleIdentifier))
        let document = editor.windows.matching(NSPredicate(format: "title CONTAINS %@", name)).firstMatch
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let file = app.windows.firstMatch.outlineRows.staticTexts[name]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.click()
        app.typeKey(.downArrow, modifierFlags: .command)
        XCTAssertTrue(document.waitForExistence(timeout: 10), app.debugDescription)
        captureWindow(document, named: "T086 ⌘↓ 使用系统关联")
        document.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(document.waitForNonExistence(timeout: 4))

        app.activate()
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["打开方式"].hover()
        let recent = app.menuBars.menuItems[application.deletingPathExtension().lastPathComponent]
        XCTAssertTrue(recent.waitForExistence(timeout: 4), app.debugDescription)
        recent.click()
        XCTAssertTrue(document.waitForExistence(timeout: 8), app.debugDescription)
        document.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertEqual(try Data(contentsOf: url), Data("Folio open fixture".utf8))
    }

    @MainActor
    func testOpenWithPickerAndSelectionFailures() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let unknown = "Draft.folio-unknown"
        try Data([0, 1, 2]).write(to: fixture.directory.appending(path: unknown))
        for name in ["Broken A", "Broken B"] {
            try FileManager.default.createSymbolicLink(at: fixture.directory.appending(path: name),
                                                       withDestinationURL: fixture.directory.appending(path: "missing"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let file = window.outlineRows.staticTexts[unknown]
        XCTAssertTrue(file.waitForExistence(timeout: 8), window.debugDescription)
        file.click()
        app.menuBars.menuBarItems["File"].click()
        XCTAssertTrue(app.menuBars.menuItems["打开"].isEnabled, app.debugDescription)
        app.menuBars.menuItems["打开方式"].hover()
        let picker = app.menuBars.menuItems["其他应用…"]
        XCTAssertTrue(picker.waitForExistence(timeout: 4), app.debugDescription)
        picker.click()
        XCTAssertTrue(app.staticTexts["选择用于打开所选项目的应用"].waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(window.sheets.firstMatch, named: "T086 为未知类型选择应用")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(window.sheets.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: unknown).firstMatch.isSelected)

        let first = window.outlineRows.staticTexts["Broken A"]
        let second = window.outlineRows.staticTexts["Broken B"]
        first.doubleClick()
        let close = app.buttons["关闭"]
        XCTAssertTrue(app.staticTexts["1 项未能打开"].waitForExistence(timeout: 4), app.debugDescription)
        close.click()
        XCUIElement.perform(withKeyModifiers: .command) { second.click() }
        app.typeKey("o", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["2 项未能打开"].waitForExistence(timeout: 4), app.debugDescription)
        for name in ["Broken A", "Broken B"] {
            XCTAssertTrue(window.sheets.staticTexts[name].exists)
        }
        captureWindow(window, named: "T086 两项打开失败分别说明")
        close.click()
        XCTAssertTrue(window.sheets.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == YES")).count, 2)
    }
}
