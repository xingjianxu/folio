import AppKit
import XCTest

@MainActor
final class CopyAsUITests: XCTestCase {
    // Both submenus can extend outside the window.
    private func captureMenu(_ app: XCUIApplication, named name: String) {
        let frame = app.windows.firstMatch.frame
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(name)（主窗口 \(Int(frame.width)) × \(Int(frame.height)) pt）"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testEditAndContextMenusUseDisplayOrderAndOnlyWriteText() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let names = ["中文 2.txt", "中文 10.txt"]
        for name in names { try Data().write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let two = window.outlineRows.staticTexts[names[0]]
        let ten = window.outlineRows.staticTexts[names[1]]
        XCTAssertTrue(ten.waitForExistence(timeout: 8))
        XCTAssertLessThan(two.frame.midY, ten.frame.midY)
        ten.click()
        XCUIElement.perform(withKeyModifiers: .command) { two.click() }
        app.typeKey("c", modifierFlags: .command)
        let board = NSPasteboard.general
        XCTAssertNotNil(board.availableType(from: [.fileURL]))
        app.menuBars.menuBarItems["Edit"].click()
        app.menuBars.menuItems["复制为"].hover()
        let shell = app.menuBars.menuItems["Shell 转义路径"]
        XCTAssertTrue(shell.waitForExistence(timeout: 4), app.debugDescription)
        captureMenu(app, named: "T091 编辑菜单复制为 Shell 转义路径")
        shell.click()
        let paths = names.map { "'\(fixture.directory.appending(path: $0).path)'" }
        XCTAssertEqual(board.string(forType: .string), paths.joined(separator: "\n"))
        XCTAssertNil(board.availableType(from: [.fileURL, .init("cn.bixlab.Folio.resource")]))
        ten.rightClick()
        window.menuItems["复制为"].hover()
        let relative = window.menuItems["相对路径"]
        XCTAssertTrue(relative.waitForExistence(timeout: 4), app.debugDescription)
        captureMenu(app, named: "T091 多选右键复制相对路径")
        relative.click()
        XCTAssertEqual(board.string(forType: .string), names.joined(separator: "\n"))
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == YES")).count, 2)
        XCUIElement.perform(withKeyModifiers: .command) { ten.click() }
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == YES")).count, 1)
        ten.rightClick()
        window.menuItems["复制为"].hover()
        let stem = window.menuItems["无扩展名名称"]
        XCTAssertTrue(stem.waitForExistence(timeout: 4))
        captureMenu(app, named: "T091 右键未选中行仅复制其名称")
        stem.click()
        XCTAssertEqual(board.string(forType: .string), "中文 10")
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: names[0]).firstMatch.isSelected)
    }

    func testSampleRowOnlyEnablesNameFormats() {
        let app = launchFolio()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        row.rightClick()
        window.menuItems["复制为"].hover()
        let name = window.menuItems["文件名"]
        XCTAssertTrue(name.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(window.menuItems["完整路径"].isEnabled)
        XCTAssertFalse(window.menuItems["文件 URL"].isEnabled)
        captureMenu(app, named: "T091 无本机路径的项目仅可复制名称")
        name.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Notes.md")
    }
}
