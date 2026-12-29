import AppKit
import XCTest

@MainActor
final class SpringNavigationUITests: XCTestCase {
    private let files = FileManager.default

    private func drag(_ source: XCUIElement, to target: XCUIElement, name: String, duration: TimeInterval = 2,
                      offset: CGVector = CGVector(dx: 0.5, dy: 0.5)) {
        let timer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { _ in
            MainActor.assumeIsolated {
                let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                attachment.name = name
                attachment.lifetime = .keepAlways
                XCTContext.runActivity(named: "检查悬停") { $0.add(attachment) }
            }
        }
        defer { timer.invalidate() }
        let center = CGVector(dx: 0.5, dy: 0.5)
        source.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.2, thenDragTo: target.coordinate(withNormalizedOffset: offset),
            withVelocity: .fast, thenHoldForDuration: duration
        )
    }

    func testSpringFolder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Album/Cover")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = fixture.directory.appending(path: "Draft.txt")
        let content = Data("Original".utf8)
        try content.write(to: draft)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let album = window.outlineRows.containing(.staticText, identifier: "Album").firstMatch
        XCTAssertTrue(album.wait(for: \.isHittable, toEqual: true, timeout: 8))
        drag(rows["Draft.txt"], to: album, name: "T095 连续悬停", duration: 3.5,
             offset: CGVector(dx: 0.35, dy: 0.5))
        captureWindow(window, named: "T095 悬停打开")
        XCTAssertTrue(rows["Draft.txt"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Draft.txt")), content)
        XCTAssertFalse(files.fileExists(atPath: draft.path))
    }

    func testThroughTabAndTwoFolders() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Projects/Album")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = fixture.directory.appending(path: "Draft.txt")
        let content = Data("Original".utf8)
        try content.write(to: draft)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Projects"].waitForExistence(timeout: 8))
        rows["Projects"].doubleClick()
        XCTAssertTrue(rows["Album"].waitForExistence(timeout: 5))
        rows["Album"].doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        window.buttons["newLocationTab"].click()
        let input = rows["Draft.txt"]
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        let tabs = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'locationTab.'"))
        captureWindow(window, named: "T095 起始标签")
        XCUIElement.perform(withKeyModifiers: [.command, .option]) {
            drag(input, to: tabs["Album"], name: "T095 跨标签等待选择动作")
        }
        guard app.menuItems["移动到这里"].waitForExistence(timeout: 4) else { return XCTFail("缺少操作菜单") }
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rows["Projects"].waitForExistence(timeout: 5))
        XCTAssertEqual(window.buttons["editPath"].value as? String, fixture.directory.path)
        XCTAssertEqual(try Data(contentsOf: draft), content)
        window.buttons["jobStatus"].click()
        XCTAssertTrue(app.staticTexts["暂无后台任务"].waitForExistence(timeout: 4))
        captureWindow(app.popovers.firstMatch, named: "T095 取消返回起始标签，无后台任务")
        app.typeKey(.escape, modifierFlags: [])
        drag(input, to: tabs["Album"], name: "T095 跨标签高亮二级目录")
        XCTAssertEqual(window.buttons["editPath"].value as? String, folder.path)
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        XCTAssertFalse(files.fileExists(atPath: draft.path))
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Draft.txt")), content)
        captureWindow(window, named: "T095 提交成功")
        tabs["Fixture"].click()
        XCTAssertTrue(rows["Projects"].waitForExistence(timeout: 5))
    }

    func testTreeAndAncestorPath() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Album")
        try files.createDirectory(at: folder.appending(path: "Cover"), withIntermediateDirectories: true)
        let draft = fixture.directory.appending(path: "Draft.txt")
        let content = Data("Original".utf8)
        try content.write(to: draft)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let tree = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.tree.'"))
        guard rows["Album"].waitForExistence(timeout: 8) else { return XCTFail("未读取目录") }
        // Keep the drag target inside the visible sidebar in a short window.
        window.buttons["sidebar.section.locations"].click()
        window.buttons["展开Fixture"].click()
        guard tree["Album"].wait(for: \.isHittable, toEqual: true, timeout: 5) else { return XCTFail(window.debugDescription) }
        let input = rows["Draft.txt"]
        drag(input, to: tree["Album"], name: "T095 目录树临时展开")
        XCTAssertTrue(input.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Draft.txt")), content)
        XCTAssertFalse(tree["Cover"].exists)
        rows["Album"].doubleClick()
        guard input.waitForExistence(timeout: 5) else { return XCTFail("未打开 Album") }
        let path = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'breadcrumb.'"))
        drag(input, to: path["Fixture"], name: "T095 祖先路径临时打开")
        XCTAssertTrue(rows["Album"].waitForExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: draft), content)
        captureWindow(window, named: "T095 放回祖先目录")
    }

    func testEdgeScrollRestoresRowAfterInvalidDrop() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for index in 1...80 {
            try Data().write(to: fixture.directory.appending(path: "Note \(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["Note 1.txt"]
        guard first.waitForExistence(timeout: 8) else { return XCTFail("缺少首行") }
        let before = first.frame.midY
        let bottom = 1 - 29 / window.frame.height
        drag(first, to: window, name: "T095 列表边缘滚动", duration: 2.5, offset: CGVector(dx: 0.6, dy: bottom))
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertEqual(first.frame.midY, before, accuracy: 1)
        captureWindow(window, named: "T095 无效投放恢复原首行")
        window.buttons["jobStatus"].click()
        XCTAssertTrue(app.staticTexts["暂无后台任务"].waitForExistence(timeout: 4))
    }
}
