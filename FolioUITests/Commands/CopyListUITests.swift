import AppKit
import XCTest

@MainActor
final class CopyListUITests: XCTestCase {
    private func capture(_ app: XCUIApplication, _ title: String) {
        let frame = app.windows.firstMatch.frame
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(title)（\(Int(frame.width)) × \(Int(frame.height)) pt）"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testListsFromContextMenuRespectSelectionAndDisplayOrder() throws {
        let app = launchFolio()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let names = ["Photo 2.jpg", "Photo 10.jpg"]
        let two = window.outlineRows.staticTexts[names[0]]
        let ten = window.outlineRows.staticTexts[names[1]]
        XCTAssertTrue(ten.waitForExistence(timeout: 5))
        ten.click()
        XCUIElement.perform(withKeyModifiers: .command) { two.click() }
        two.rightClick()
        window.menuItems["复制为"].hover()
        window.menuItems["文件名列表"].hover()
        let json = window.menuItems["JSON"]
        XCTAssertTrue(json.waitForExistence(timeout: 4), app.debugDescription)
        capture(app, "T092 右键复制 JSON 文件名列表")
        json.click()
        let result = try XCTUnwrap(NSPasteboard.general.string(forType: .string))
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(result.utf8)), names)
        XCTAssertNil(NSPasteboard.general.availableType(from: [.fileURL]))
    }

    func testPresetValidationAndBothMenus() {
        let app = launchFolio()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        app.menuBars.menuBarItems["Edit"].click()
        app.menuBars.menuItems["复制为"].hover()
        app.menuBars.menuItems["管理格式预设…"].click()
        let name = app.textFields["copyPresetName"]
        let format = app.textFields["copyPresetTemplate"]
        let save = app.buttons["保存预设"]
        XCTAssertTrue(name.waitForExistence(timeout: 4), app.debugDescription)
        name.click()
        app.typeText("Report")
        format.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("{{missing}}")
        XCTAssertFalse(save.isEnabled)
        let problem = app.staticTexts["copyPresetProblem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(problem.value as? String, "未知占位符：{{missing}}")
        capture(app, "T092 未知占位符禁用保存")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("$(echo {{name}}) | {{type}}")
        XCTAssertTrue(save.isEnabled)
        capture(app, "T092 预览与保存属性预设")
        save.click()
        XCTAssertTrue(name.waitForNonExistence(timeout: 4))
        app.menuBars.menuBarItems["Edit"].click()
        app.menuBars.menuItems["复制为"].hover()
        app.menuBars.menuItems["已存预设"].hover()
        let report = app.menuBars.menuItems["Report"]
        XCTAssertTrue(report.waitForExistence(timeout: 4), app.debugDescription)
        capture(app, "T092 编辑菜单应用预设")
        report.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "$(echo Notes.md) | MD")
        let photo = window.outlineRows.staticTexts["Photo 2.jpg"]
        photo.rightClick()
        window.menuItems["复制为"].hover()
        window.menuItems["已存预设"].hover()
        let contextReport = window.menuItems["Report"]
        XCTAssertTrue(contextReport.waitForExistence(timeout: 4), app.debugDescription)
        contextReport.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "$(echo Photo 2.jpg) | JPG")
    }
}
