import XCTest

@MainActor
final class CommandNavigationUITests: XCTestCase {
    func testPreviewCopiesAndRestoresResultsWithoutChangingBrowser() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Draft A.txt", "Draft B.txt", "Original.md"] {
            try Data("File \(name)".utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let owner = app.windows.containing(.button, identifier: "toggleSplitPane").firstMatch
        let original = owner.outlineRows.containing(.staticText, identifier: "Original.md").firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 7))
        original.click()
        app.typeKey("p", modifierFlags: [.command, .shift])
        let panel = app.windows["commandCenter"]
        let input = panel.textFields["commandQuery"]
        XCTAssertTrue(input.waitForExistence(timeout: 3))
        app.typeText("Draft ")
        XCTAssertEqual(input.value as? String, "Draft ")
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(panel.buttons["Draft B.txt"].isSelected, panel.debugDescription)
        app.typeKey(.space, modifierFlags: [])
        let preview = panel.staticTexts["commandPreviewTitle"]
        XCTAssertTrue(preview.waitForExistence(timeout: 4), panel.debugDescription)
        XCTAssertEqual(preview.value as? String, "Draft B.txt")
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertEqual(preview.value as? String, "Draft A.txt")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(preview.waitForNonExistence(timeout: 3))
        XCTAssertTrue(panel.buttons["Draft A.txt"].isSelected)
        app.typeKey("c", modifierFlags: .command)
        let message = panel.staticTexts["commandNotice"]
        XCTAssertTrue(message.waitForExistence(timeout: 3))
        XCTAssertEqual(message.value as? String, "已复制项目")
        app.typeKey("c", modifierFlags: [.command, .option])
        expectation(for: NSPredicate(format: "value == %@", "已复制路径"), evaluatedWith: message)
        waitForExpectations(timeout: 3)
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue((input.value as? String)?.hasSuffix("/Draft A.txt") == true)
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Draft A")
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("c", modifierFlags: .command)
        app.typeKey("v", modifierFlags: .command)
        XCTAssertEqual(input.value as? String, "Draft A")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        XCTAssertTrue(original.isSelected)
    }

    func testNewTabOtherPaneSwitchAndClearDirectoryHistory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Alpha", "Bravo"] {
            let folder = fixture.directory.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appending(path: name + ".txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let browser = app.windows.containing(.button, identifier: "toggleSplitPane").firstMatch
        let rows = browser.outlineRows.staticTexts
        XCTAssertTrue(rows["Alpha"].waitForExistence(timeout: 7))
        let tabs = browser.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"))
        let panel = app.windows["commandCenter"]
        let field = panel.textFields["commandQuery"]
        func query(_ value: String, hit: String) {
            app.typeKey("p", modifierFlags: [.command, .shift])
            XCTAssertTrue(field.waitForExistence(timeout: 4), app.debugDescription)
            app.typeText(value)
            XCTAssertTrue(panel.buttons[hit].waitForExistence(timeout: 3), panel.debugDescription)
        }
        query("/Alpha", hit: "Alpha")
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(rows["Alpha.txt"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(tabs.count, 2)
        app.typeKey("d", modifierFlags: .command)
        query("*Alpha", hit: "Alpha")
        app.typeKey(.escape, modifierFlags: [])
        query("%Fixture", hit: "Fixture")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(rows["Bravo"].waitForExistence(timeout: 5))
        query("/Bravo", hit: "Bravo")
        app.typeKey(.return, modifierFlags: .option)
        XCTAssertTrue(rows["Bravo.txt"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(rows["Alpha"].exists)
        XCTAssertEqual(tabs.count, 3)
        query("~Alpha", hit: "Alpha")
        app.typeKey(.return, modifierFlags: .option)
        XCTAssertTrue(rows["Alpha.txt"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(rows["Bravo.txt"].exists)
        XCTAssertEqual(tabs.count, 4)
        query("~", hit: "Bravo")
        panel.buttons["清空访问记录…"].click()
        panel.buttons["确认清空"].click()
        XCTAssertTrue(panel.staticTexts["noCommandResults"].waitForExistence(timeout: 3), panel.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
    }
}
