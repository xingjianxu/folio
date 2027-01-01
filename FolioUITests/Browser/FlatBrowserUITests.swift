import XCTest

@MainActor
final class FlatBrowserUITests: XCTestCase {
    func testGroupedOriginsAndClose() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let folders = ["East", "West", "Empty"]
        let root = fixture.directory
        for name in folders {
            let directory = root.appending(path: name)
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            if name != "Empty" {
                try Data(name.utf8).write(to: directory.appending(path: "Photo.jpg"))
            }
        }
        let note = root.appending(path: "Notes.txt")
        try Data().write(to: note)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let disclosure = window.outlineRows.descendants(matching: .any)["fileDisclosure.Empty"].firstMatch
        let mode = window.descendants(matching: .any)["flatMode"].firstMatch
        let viewMenu = window.toolbars.descendants(matching: .any)["viewOptions"].firstMatch
        func choose(_ trigger: XCUIElement, _ name: String) {
            trigger.click()
            let option = app.menuItems[name].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 3), app.debugDescription)
            option.click()
        }
        XCTAssertTrue(rows["West"].waitForExistence(timeout: 8))
        XCTAssertTrue(disclosure.exists)
        rows["West"].click()
        choose(viewMenu, "平铺浏览")
        XCTAssertTrue(rows["Photo.jpg"].firstMatch.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertEqual(rows.matching(identifier: "Photo.jpg").count, 2)
        XCTAssertFalse(rows["East"].exists)
        XCTAssertTrue(rows["Notes.txt"].exists)
        XCTAssertTrue(window.fileHeader("访问时间").exists)
        XCTAssertFalse(window.fileHeader("来源目录").exists)
        window.fileHeader("名称").rightClick()
        window.menuItems["来源目录"].click()
        XCTAssertTrue(window.fileHeader("来源目录").waitForExistence(timeout: 3))
        captureWindow(window, named: "T125 仅文件与重名来源")
        window.buttons["flatOptions"].click()
        let input = app.textFields["flatExtensions"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        input.click()
        input.typeText("JPG")
        captureWindow(window, named: "T125 设置扩展名")
        app.buttons["applyFlat"].click()
        XCTAssertTrue(rows["Notes.txt"].waitForNonExistence(timeout: 4))
        choose(mode, "按目录分组")
        let east = rows[root.appending(path: "East").path].firstMatch
        let west = rows[root.appending(path: "West").path].firstMatch
        XCTAssertTrue(west.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertLessThan(east.frame.midY, west.frame.midY)
        XCTAssertFalse(rows["Notes.txt"].exists)
        east.click()
        app.typeKey("a", modifierFlags: .command)
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == true")).count, 2)
        captureWindow(window, named: "T125 按来源分组并跨目录全选")
        choose(mode, "目录与文件")
        XCTAssertTrue(rows["Empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(disclosure.exists)
        XCTAssertEqual(rows.matching(identifier: "Photo.jpg").count, 2)
        XCTAssertFalse(rows["Notes.txt"].exists)
        captureWindow(window, named: "T125 目录与文件并列")
        choose(mode, "仅空目录")
        XCTAssertTrue(rows["Photo.jpg"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(rows["Empty"].exists)
        XCTAssertFalse(rows["East"].exists)
        window.fileHeader("名称").rightClick()
        window.menuItems["来源目录"].click()
        XCTAssertTrue(window.fileHeader("来源目录").waitForNonExistence(timeout: 3))
        window.buttons["closeFlat"].click()
        XCTAssertTrue(rows["Notes.txt"].waitForExistence(timeout: 6))
        XCTAssertTrue(disclosure.exists)
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "West").firstMatch.isSelected)
        XCTAssertFalse(rows["Photo.jpg"].firstMatch.exists)
        captureWindow(window, named: "T125 关闭后恢复原目录与选区")

        for name in ["East", "West"] {
            choose(viewMenu, "平铺浏览")
            XCTAssertTrue(rows["Photo.jpg"].firstMatch.waitForExistence(timeout: 5))
            window.fileHeader("名称").rightClick()
            window.menuItems["来源目录"].click()
            let parent = root.appending(path: name)
            let path = rows[parent.path].firstMatch
            XCTAssertTrue(path.waitForExistence(timeout: 5))
            path.click()
            window.buttons["flatOrigin"].click()
            XCTAssertTrue(mode.waitForNonExistence(timeout: 6), window.debugDescription)
            XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Photo.jpg").firstMatch.isSelected)
            XCTAssertEqual(window.buttons["editPath"].value as? String, parent.path)
            captureWindow(window, named: "T125 原位置 " + name)
            window.buttons["goBack"].click()
            XCTAssertTrue(rows["Notes.txt"].waitForExistence(timeout: 6))
        XCTAssertTrue(disclosure.exists)
            XCTAssertEqual(try Data(contentsOf: parent.appending(path: "Photo.jpg")), Data(name.utf8))
        }
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: root.path)), Set(folders + ["Notes.txt"]))
    }
}
