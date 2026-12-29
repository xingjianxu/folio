import XCTest

@MainActor
final class PaneLinkUITests: XCTestCase {
    func testPairedRootsAndMissingDirectory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for path in ["Alpha/Common/OnlyHere", "Beta/Common"] {
            try FileManager.default.createDirectory(at: fixture.directory.appending(path: path),
                                                    withIntermediateDirectories: true)
        }
        for name in ["Alpha", "Beta"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: "\(name)/Common/Both.txt"))
        }
        try Data().write(to: fixture.directory.appending(path: "Beta/Common/Keep.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let rows = window.outlineRows.staticTexts
        func command(_ name: String) {
            let menu = window.descendants(matching: .any)["paneDirection"]
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
            menu.click()
            let action = app.menuItems[name]
            XCTAssertTrue(action.waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(action.isEnabled)
            // A long menu opened in the bottom pane can scroll as the
            // pointer enters it. Target the item after that movement.
            action.hover()
            action.click()
            XCTAssertTrue(action.waitForNonExistence(timeout: 3), window.debugDescription)
        }
        XCTAssertTrue(rows["Alpha"].waitForExistence(timeout: 8))
        rows["Alpha"].doubleClick()
        XCTAssertTrue(rows["Common"].waitForExistence(timeout: 5))
        command("新建联动组…")
        let field = window.textFields["paneLinkName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("Print")
        window.buttons["创建"].click()
        XCTAssertTrue(window.descendants(matching: .any)["paneLinkGroup"].waitForExistence(timeout: 5))
        command("向下拆分面板")
        XCTAssertTrue(rows["Beta"].waitForExistence(timeout: 5))
        rows["Beta"].doubleClick()
        let common = rows.matching(identifier: "Common")
        XCTAssertTrue(common.element(boundBy: 1).waitForExistence(timeout: 5))
        command("加入「Print」 · 蓝色")
        common.element(boundBy: 0).doubleClick()
        XCTAssertTrue(rows["Keep.txt"].waitForExistence(timeout: 5))
        let shared = rows.matching(identifier: "Both.txt")
        XCTAssertTrue(shared.element(boundBy: 1).waitForExistence(timeout: 5))
        shared.element(boundBy: 0).click()
        let selected = window.outlineRows.matching(NSPredicate(format: "selected == true"))
        XCTAssertTrue(selected.element(boundBy: 1).waitForExistence(timeout: 5))
        captureWindow(window, named: "T119 两个根目录下的对应路径和选区")
        rows["OnlyHere"].doubleClick()
        let paused = window.descendants(matching: .any)["paneLinkPaused"]
        XCTAssertTrue(paused.waitForExistence(timeout: 5))
        XCTAssertTrue(rows["Keep.txt"].exists)
        XCTAssertEqual(shared.count, 1)
        captureWindow(window, named: "T119 下栏缺少对应目录，保留原位置")

        rows["Keep.txt"].click()
        command("新建检查器面板")
        let follow = window.descendants(matching: .any)["toolFollowMenu"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        follow.click()
        let group = app.menuItems["联动组「Print」 · 蓝色"]
        XCTAssertTrue(group.waitForExistence(timeout: 3))
        group.click()
        let name = window.descendants(matching: .any)["inspectorName"]
        XCTAssertTrue(name.wait(for: \.label, toEqual: "名称，Keep.txt", timeout: 5))
        command("向下拆分面板")
        let active = window.descendants(matching: .any)["activePaneMarker"]
        XCTAssertTrue(active.wait(for: \.label, toEqual: "当前浏览面板：面板 3", timeout: 5),
                      window.debugDescription)
        XCTAssertTrue(rows["Alpha"].waitForExistence(timeout: 8), window.debugDescription)
        rows["Alpha"].click()
        XCTAssertEqual(name.label, "名称，Keep.txt")
        captureWindow(window, named: "T119 联动检查器不随组外面板切换")
    }
}
