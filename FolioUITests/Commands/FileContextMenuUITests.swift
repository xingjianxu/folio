import AppKit
import XCTest

@MainActor
final class FileContextMenuUITests: XCTestCase {
    func testRightClickAfterTagFilterTargetsTheVisibleRow() {
        continueAfterFailure = false
        let app = launchFolio()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let report = window.outlineRows.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(report.exists)

        app.typeKey("k", modifierFlags: .command)
        let query = app.textFields["commandQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        query.typeText("#delivery")
        let tag = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交付")).firstMatch
        XCTAssertTrue(tag.waitForExistence(timeout: 3))
        query.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.descendants(matching: .any)["tagNavigationBar"].waitForExistence(timeout: 3))
        XCTAssertTrue(notes.waitForNonExistence(timeout: 3))
        XCTAssertTrue(report.exists)
        report.rightClick()
        XCTAssertTrue(window.menuItems["Report.pdf"].waitForExistence(timeout: 3), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testOpenWithShowsDefaultApplicationWithoutChangingSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let url = fixture.directory.appending(path: "Example.txt")
        try Data().write(to: url)
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let selected = window.outlineRows.containing(.staticText, identifier: "Keep.txt").firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        selected.click()
        window.outlineRows.staticTexts["Example.txt"].rightClick()
        window.menuItems["打开方式"].hover()
        let preferred = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: url))
        let label = preferred.deletingPathExtension().lastPathComponent + "（默认）"
        XCTAssertTrue(window.menuItems[label].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(window.menuItems["其他应用…"].exists)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(selected.isSelected)
    }

    func testClickOutsideSelectionCancelAndOpenFolderThenCreate() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let file = window.outlineRows.containing(.staticText, identifier: "Keep.txt").firstMatch
        let directory = window.outlineRows.staticTexts["Artwork"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.click()
        directory.rightClick()
        captureWindow(window, named: "T087 右键未选中的目录")
        let open = window.menuItems["打开文件夹"]
        XCTAssertTrue(open.waitForExistence(timeout: 3), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(file.isSelected)
        app.typeText("keep")
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(directory.waitForExistence(timeout: 4))
        directory.rightClick()
        open.click()
        let empty = window.staticTexts["此文件夹为空"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        empty.rightClick()
        captureWindow(window, named: "T087 空文件夹新建")
        window.menuItems["新建文件夹…"].click()
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("Design")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.outlineRows.staticTexts["Design"].waitForExistence(timeout: 5))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "Design").path))
    }

    func testFileMultipleSelectionAndBlankArea() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["One.jpg", "Two.zip"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let one = window.outlineRows.staticTexts["One.jpg"]
        let two = window.outlineRows.staticTexts["Two.zip"]
        XCTAssertTrue(one.waitForExistence(timeout: 8))
        one.click()
        XCUIElement.perform(withKeyModifiers: .option) {
            two.rightClick()
            captureWindow(window, named: "T087 Option 替代为复制完整路径")
            window.menuItems["复制完整路径"].click()
        }
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "One.jpg").firstMatch.isSelected)
        two.rightClick()
        captureWindow(window, named: "T087 单个压缩包")
        window.menuItems["重命名…"].click()
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "Two.zip")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        two.click()
        XCUIElement.perform(withKeyModifiers: .command) { one.click() }
        XCUIElement.perform(withKeyModifiers: .command) { two.rightClick() }
        captureWindow(window, named: "T087 选区内右键")
        XCTAssertFalse(window.menuItems["重命名…"].isEnabled)
        XCTAssertTrue(window.menuItems["已选择 2 项"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == YES")).count, 2)
        two.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 80)).rightClick()
        captureWindow(window, named: "T087 列表空白区域")
        window.menuItems["新建文件…"].click()
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == YES")).count, 2)
    }
}
