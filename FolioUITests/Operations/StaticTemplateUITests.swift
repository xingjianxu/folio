import XCTest

@MainActor
final class StaticTemplateUITests: XCTestCase {
    func testFileTemplateCopiesLiteralTextAndStopsAfterTheOriginalIsMoved() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let root = fixture.directory
        let file = root.appending(path: "Note.txt")
        let bytes = Data("{{name}}".utf8)
        try bytes.write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let note = rows.containing(.staticText, identifier: "Note.txt").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 8), window.debugDescription)
        note.click()
        app.typeKey("n", modifierFlags: [.command, .option])
        let save = app.buttons["saveTemplate"]
        XCTAssertTrue(save.waitForExistence(timeout: 4), window.debugDescription)
        save.click()
        let field = app.textFields["itemName"]
        field.click()
        app.typeText("Copy.txt")
        XCTAssertFalse(app.checkBoxes["openAfterCreation"].exists)
        captureWindow(window, named: "T099 文件模板按指定名称复制")
        app.buttons["confirmItemName"].click()
        let copy = rows.containing(.staticText, identifier: "Copy.txt").firstMatch
        XCTAssertTrue(copy.wait(for: \.isSelected, toEqual: true, timeout: 8), window.debugDescription)
        XCTAssertEqual(try Data(contentsOf: root.appending(path: "Copy.txt")), bytes)
        try FileManager.default.moveItem(at: file, to: root.appending(path: "Moved.txt"))
        XCTAssertTrue(note.waitForNonExistence(timeout: 6), window.debugDescription)
        app.typeKey("n", modifierFlags: [.command, .option])
        let picker = app.popUpButtons["staticTemplates"]
        XCTAssertTrue(picker.waitForExistence(timeout: 4))
        picker.click()
        app.menuItems["Note.txt"].click()
        field.click()
        app.typeText("Missing.txt")
        app.buttons["confirmItemName"].click()
        XCTAssertTrue(app.staticTexts["itemNameError"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Missing.txt").path))
        captureWindow(window, named: "T099 模板缺失保留输入且未写入")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testSaveReuseCorrectConflictAndRemoveDirectoryReference() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let root = fixture.directory
        let template = root.appending(path: "Starter")
        try files.createDirectory(at: template.appending(path: "Data/Empty"), withIntermediateDirectories: true)
        let script = Data("#!/bin/sh\necho {{name}}".utf8)
        let original = template.appending(path: "init.sh")
        try script.write(to: original)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let starter = rows.containing(.staticText, identifier: "Starter").firstMatch
        XCTAssertTrue(starter.waitForExistence(timeout: 8), window.debugDescription)
        starter.click()
        app.typeKey("n", modifierFlags: [.command, .shift])
        let save = app.buttons["saveTemplate"]
        XCTAssertTrue(save.waitForExistence(timeout: 4), window.debugDescription)
        save.click()
        let picker = app.popUpButtons["staticTemplates"]
        XCTAssertTrue(picker.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertFalse(app.checkBoxes["batchCreation"].isEnabled)
        XCTAssertFalse(app.checkBoxes["moveSelection"].exists)
        XCTAssertFalse(app.checkBoxes["openAfterCreation"].exists)
        captureWindow(window, named: "T099 保存目录模板")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(picker.waitForNonExistence(timeout: 4))

        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(picker.waitForExistence(timeout: 4))
        picker.click()
        app.menuItems["Starter"].click()
        let field = app.textFields["itemName"]
        field.click()
        app.typeText("Starter")
        app.buttons["confirmItemName"].click()
        XCTAssertTrue(app.staticTexts["itemNameError"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), ["Starter"])
        captureWindow(window, named: "T099 模板重名停止")
        field.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Project")
        XCTAssertEqual(field.value as? String, "Project")
        app.buttons["confirmItemName"].click()
        let copy = rows.containing(.staticText, identifier: "Project").firstMatch
        XCTAssertTrue(copy.wait(for: \.isSelected, toEqual: true, timeout: 8), window.debugDescription)
        let output = root.appending(path: "Project")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: output.appending(path: "Data/Empty").path), [])
        XCTAssertEqual(try Data(contentsOf: output.appending(path: "init.sh")), script)
        try Data().write(to: output.appending(path: "init.sh"))
        XCTAssertEqual(try Data(contentsOf: original), script)
        captureWindow(window, named: "T099 选中副本且原件保留")

        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(picker.waitForExistence(timeout: 4))
        picker.click()
        app.menuItems["Starter"].click()
        app.buttons["removeTemplate"].click()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 4))
        XCTAssertEqual(try Data(contentsOf: original), script)
        captureWindow(window, named: "T099 移除引用后恢复普通新建")
        app.typeKey(.escape, modifierFlags: [])
    }
}
