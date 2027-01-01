import AppKit
import XCTest

@MainActor
final class DoubleClickInteractionUITests: XCTestCase {
    func testRapidDoubleClicksEnterNestedFolders() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "First/Inner/Third")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "Last.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let first = rows.staticTexts["First"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        let point = window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: first.frame.midX - window.frame.minX, dy: first.frame.midY - window.frame.minY)
        )
        for name in ["Inner", "Third", "Last.txt"] {
            point.doubleClick()
            XCTAssertTrue(rows.staticTexts[name].waitForExistence(timeout: 4), name)
        }
        point.click()
        let document = rows.containing(.staticText, identifier: "Last.txt").firstMatch
        XCTAssertTrue(document.isSelected)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testDoubleClickOnBlankSpaceOrSelectionMarkDoesNotEnterFolder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try createFolder("Destination", containing: "Inside.txt", in: fixture)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }

        let rows = app.windows.firstMatch.outlineRows
        let folder = rows.staticTexts["Destination"]
        XCTAssertTrue(folder.waitForExistence(timeout: 8))
        folder.click()
        folder.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            .withOffset(.init(dx: 0, dy: 60)).doubleClick()
        XCTAssertTrue(folder.exists, "双击空白处后目录消失。\(app.debugDescription)")
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems.matching(identifier: "选择模式").firstMatch.hover()
        app.menuBars.menuItems["专业选择"].click()
        let mark = rows.images["selectionMark.Destination"]
        XCTAssertTrue(mark.waitForExistence(timeout: 3), "未显示专业选择标记。\(app.debugDescription)")
        mark.doubleClick()
        XCTAssertTrue(folder.exists, "双击选择标记后目录消失。\(app.debugDescription)")
        folder.doubleClick()
        XCTAssertTrue(rows.staticTexts["Inside.txt"].waitForExistence(timeout: 5), "双击目录名称后未进入目录。\(app.debugDescription)")
        XCTAssertFalse(folder.exists)
    }

    func testFirstDoubleClickActivatesAnotherWindowAndEntersItsFolder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try createFolder("Destination", containing: "Inside.txt", in: fixture)
        try createFolder("Front", containing: "Front.txt", in: fixture)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }

        let windows = app.windows.containing(.button, identifier: "toggleSplitPane")
        XCTAssertTrue(windows.firstMatch.outlineRows.staticTexts["Destination"].waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        let newWindow = windows.firstMatch
        let frontFolder = newWindow.outlineRows.staticTexts["Front"]
        XCTAssertTrue(frontFolder.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(windows.count, 2)
        frontFolder.doubleClick()

        let foreground = windows.containing(.staticText, identifier: "Front.txt").firstMatch
        let background = windows.containing(.staticText, identifier: "Destination").firstMatch
        XCTAssertTrue(foreground.waitForExistence(timeout: 5), app.debugDescription)
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()

        let destination = background.outlineRows.staticTexts["Destination"]
        let point = CGPoint(x: destination.frame.midX, y: destination.frame.midY)
        XCTAssertFalse(foreground.frame.contains(point), app.debugDescription)
        destination.doubleClick()
        XCTAssertTrue(windows.containing(.staticText, identifier: "Inside.txt").firstMatch.waitForExistence(
            timeout: 5), app.debugDescription)
        XCTAssertTrue(foreground.outlineRows.staticTexts["Front.txt"].exists)
    }

    func testFirstDoubleClickAfterSwitchingTabsAtTheSamePath() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try createFolder("Destination", containing: "Inside.txt", in: fixture)
        for name in ["First.txt", "Second.txt"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let first = rows.containing(.staticText, identifier: "First.txt").firstMatch
        let second = rows.containing(.staticText, identifier: "Second.txt").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        window.buttons["newLocationTab"].firstMatch.click()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.click()
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertEqual(tabs.count, 2)

        tabs.element(boundBy: 0).click()
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 5))
        rows.staticTexts["Destination"].doubleClick()
        XCTAssertTrue(rows.staticTexts["Inside.txt"].waitForExistence(timeout: 5))
        tabs.element(boundBy: 1).click()
        XCTAssertTrue(second.wait(for: \.isSelected, toEqual: true, timeout: 5))
        rows.staticTexts["Destination"].doubleClick()
        XCTAssertTrue(rows.staticTexts["Inside.txt"].waitForExistence(timeout: 5))
    }

    func testCommandDoubleClickKeepsTheOtherSelectedRows() throws {
        try verifyModifiedDoubleClick(.command, preselectMiddle: true)
    }

    func testShiftDoubleClickKeepsTheSelectedRange() throws {
        try verifyModifiedDoubleClick(.shift, preselectMiddle: false)
    }

    func testGridCommandDoubleClickKeepsTheOtherSelectedItems() throws {
        try verifyModifiedDoubleClick(.command, preselectMiddle: true, inGrid: true)
    }

    func testGridShiftDoubleClickKeepsTheSelectedRange() throws {
        try verifyModifiedDoubleClick(.shift, preselectMiddle: false, inGrid: true)
    }

    private func verifyModifiedDoubleClick(_ modifier: XCUIElement.KeyModifierFlags,
                                           preselectMiddle: Bool, inGrid: Bool = false) throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let suffix = "Folio-\(UUID().uuidString.prefix(8)).txt"
        let firstName = "A-" + suffix
        let middleName = "B-" + suffix
        let targetName = "C-" + suffix
        for name in [firstName, middleName, targetName] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        let url = fixture.directory.appending(path: targetName)
        let application = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: url))
        let editor = XCUIApplication(bundleIdentifier: try XCTUnwrap(Bundle(url: application)?.bundleIdentifier))
        func document(_ name: String) -> XCUIElement {
            editor.windows.matching(NSPredicate(format: "title CONTAINS %@", name)).firstMatch
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let rows = window.outlineRows
        XCTAssertTrue(rows.staticTexts[firstName].waitForExistence(timeout: 8))
        if inGrid {
            window.menuButtons["browserViewMenu"].click()
            app.menuItems["图标网格"].firstMatch.click()
        }
        func selectable(_ name: String) -> XCUIElement {
            inGrid ? window.buttons["gridItem." + name] : rows.containing(.staticText, identifier: name).firstMatch
        }
        func hit(_ name: String) -> XCUIElement {
            inGrid ? selectable(name) : rows.staticTexts[name]
        }
        let first = selectable(firstName)
        let middle = selectable(middleName)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        hit(firstName).click()
        if preselectMiddle {
            XCUIElement.perform(withKeyModifiers: .command) { hit(middleName).click() }
            XCTAssertTrue(middle.isSelected)
        }

        XCUIElement.perform(withKeyModifiers: modifier) { hit(targetName).doubleClick() }
        let opened = document(targetName)
        XCTAssertTrue(opened.waitForExistence(timeout: 8), "未找到目标文档窗口。\(editor.debugDescription)\n\(app.debugDescription)")
        XCTAssertFalse(document(firstName).exists)
        XCTAssertFalse(document(middleName).exists)
        opened.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(opened.waitForNonExistence(timeout: 4))
        app.activate()
        XCTAssertTrue(first.isSelected, window.debugDescription)
        XCTAssertTrue(middle.isSelected, window.debugDescription)
        if modifier == .shift {
            XCTAssertTrue(selectable(targetName).isSelected, window.debugDescription)
        }
    }

    private func createFolder(_ name: String, containing file: String, in fixture: LiveBrowserFixture) throws {
        let folder = fixture.directory.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: file))
    }
}
