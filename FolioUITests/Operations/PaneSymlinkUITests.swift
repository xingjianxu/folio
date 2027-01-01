import XCTest

@MainActor
final class PaneSymlinkUITests: XCTestCase {
    func testPickerCancelThenCreateInLockedTarget() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let folder = fixture.directory.appending(path: "Output")
        let original = fixture.directory.appending(path: "原 件.txt")
        let link = folder.appending(path: original.lastPathComponent)
        let content = Data("original content".utf8)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try content.write(to: original)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let menu = window.descendants(matching: .any)["paneDirection"]
        let rows = window.outlineRows.staticTexts
        let confirm = app.buttons["confirmTransfer"]
        let source = rows[original.lastPathComponent]
        XCTAssertTrue(source.waitForExistence(timeout: 7))
        source.click()
        menu.click()
        window.menuItems["创建符号链接…"].click()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertTrue(app.buttons["Output"].waitForExistence(timeout: 5))
        app.buttons["Output"].click()
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, link.path)
        captureWindow(window, named: "T143 单栏选择链接落点")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(try files.contentsOfDirectory(atPath: folder.path).isEmpty)

        rows["Output"].doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        source.click()
        menu.click()
        window.menuItems["锁定目标"].click()
        menu.click()
        let action = window.menuItems["在目标创建符号链接  \(folder.path)…"]
        XCTAssertTrue(action.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(action.isEnabled)
        captureWindow(window, named: "T143 锁定目标菜单")
        action.click()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["transferOrigin"].value as? String, original.path)
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, link.path)
        XCTAssertFalse(app.popUpButtons["conflictTiming"].exists)
        captureWindow(window, named: "T143 核对原件与符号链接路径")
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), app.debugDescription)
        expectation(for: NSPredicate { _, _ in files.fileExists(atPath: link.path) }, evaluatedWith: app)
        waitForExpectations(timeout: 7)
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: link.path), original.path)
        XCTAssertEqual(try Data(contentsOf: link), content)
        XCTAssertEqual(try Data(contentsOf: original), content)
        XCTAssertEqual(try files.attributesOfItem(atPath: original.path)[.type] as? FileAttributeType, .typeRegular)
    }

    func testBatchPreviewFromFileMenuContextMenuAndCommandCenter() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Output")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["One", "Two"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Output"].waitForExistence(timeout: 7))
        rows["Output"].doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(rows["One"].waitForExistence(timeout: 5))
        rows["One"].click()
        XCUIElement.perform(withKeyModifiers: .command) { rows["Two"].click() }
        let title = "在目标创建符号链接  \(folder.path)"
        let confirm = app.buttons["confirmTransfer"]
        for route in ["右键", "文件菜单", "命令中心"] {
            switch route {
            case "文件菜单":
                app.menuBars.menuBarItems["File"].click()
                app.menuBars.menuItems[title + "…"].click()
            case "右键":
                rows["One"].hover()
                rows["One"].rightClick()
                let link = window.menuItems[title + "…"]
                XCTAssertTrue(link.waitForExistence(timeout: 4), window.debugDescription)
                link.click()
            default:
                app.typeKey("p", modifierFlags: [.command, .shift])
                XCTAssertTrue(app.textFields["commandQuery"].waitForExistence(timeout: 4))
                let command = app.buttons[title]
                XCTAssertTrue(command.waitForExistence(timeout: 4))
                for _ in 0..<20 {
                    if command.isSelected { break }
                    app.typeKey(.downArrow, modifierFlags: [])
                }
                XCTAssertTrue(command.isSelected)
                app.typeKey(.return, modifierFlags: [])
            }
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(confirm.isEnabled)
            let targets = app.staticTexts.matching(identifier: "transferDestination")
            XCTAssertEqual(targets.count, 2)
            let paths = targets.allElementsBoundByIndex.compactMap { $0.value as? String }
            XCTAssertEqual(Set(paths), Set(["One", "Two"].map { folder.appending(path: $0).path }))
            captureWindow(window, named: "T143 \(route)多项确认")
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(try files.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
