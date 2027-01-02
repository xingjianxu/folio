import XCTest

@MainActor
final class TextEditorUITests: XCTestCase {
    func testEditSaveReopenAndKeepDraftOnConflict() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Draft.txt")
        let locked = fixture.directory.appending(path: "Locked.txt")
        func encoded(_ text: String) throws -> Data {
            Data([0xFF, 0xFE]) + (try XCTUnwrap(text.data(using: .utf16LittleEndian)))
        }
        try encoded("第一行\r\n第二行").write(to: file)
        try Data("Locked".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: locked.path)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["Locked.txt"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        first.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        let edit = window.buttons["editText"]
        let readonly = window.textViews.matching(NSPredicate(format: "value == %@", "Locked")).firstMatch
        XCTAssertTrue(readonly.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertFalse(edit.exists)
        captureWindow(window, named: "T239 只读文件不显示编辑")
        window.buttons["gridItem.Draft.txt"].click()
        XCTAssertTrue(edit.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        captureWindow(window, named: "T239 默认只读")
        edit.click()
        let body = app.textViews["textEditBody"]
        let save = app.buttons["textEditSave"]
        XCTAssertTrue(body.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(body.value as? String, "第一行\r\n第二行")
        XCTAssertFalse(save.isEnabled)
        body.click()
        body.typeKey(.downArrow, modifierFlags: .command)
        body.typeText("!")
        XCTAssertTrue(save.isEnabled)
        body.typeKey("z", modifierFlags: .command)
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(body.value as? String, "第一行\r\n第二行")
        body.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(save.isEnabled)
        body.typeKey("z", modifierFlags: .command)
        XCTAssertFalse(save.isEnabled)
        body.typeKey("a", modifierFlags: .command)
        body.typeText("first")
        body.typeKey(.return, modifierFlags: [])
        body.typeText("second")
        XCTAssertTrue(save.isEnabled)
        captureWindow(window, named: "T239 编辑 UTF-16 LE 文本")
        body.typeKey("w", modifierFlags: .command)
        let keep = app.buttons["继续编辑"]
        XCTAssertTrue(keep.waitForExistence(timeout: 4), app.debugDescription)
        captureWindow(window, named: "T239 关闭前询问未保存更改")
        keep.click()
        XCTAssertEqual(body.value as? String, "first\r\nsecond")
        app.typeKey("s", modifierFlags: .command)
        if !body.waitForNonExistence(timeout: 3), app.staticTexts["文本已保存"].exists {
            app.buttons["好"].firstMatch.click()
        }
        XCTAssertTrue(body.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: file), try encoded("first\r\nsecond"))
        let preview = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "second")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(window, named: "T239 保存后显示新文本")
        edit.click()
        XCTAssertTrue(body.waitForExistence(timeout: 6))
        XCTAssertEqual(body.value as? String, "first\r\nsecond")
        body.click()
        body.typeKey("a", modifierFlags: .command)
        body.typeText("draft")
        let external = try encoded("outside")
        try external.write(to: file)
        save.click()
        XCTAssertTrue(app.staticTexts["未能保存文本"].waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(window, named: "T239 外部更改拒绝覆盖")
        app.buttons["好"].firstMatch.click()
        XCTAssertEqual(body.value as? String, "draft")
        body.typeKey("q", modifierFlags: .command)
        XCTAssertFalse(keep.exists)
        quitFolio(in: app)
        XCTAssertTrue(keep.waitForExistence(timeout: 4), app.debugDescription)
        keep.click()
        XCTAssertEqual(body.value as? String, "draft")
        app.buttons["textEditClose"].click()
        app.buttons["放弃更改"].click()
        XCTAssertTrue(body.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: file), external)
    }

    func testNonDefaultEncodingInPreviewPaneAndSaveOnClose() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "History.txt")
        let original = "Café\r\nLine\rFinal\n"
        let bytes = try XCTUnwrap(original.data(using: .isoLatin1))
        try bytes.write(to: file)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let row = window.outlineRows.staticTexts["History.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        window.descendants(matching: .any)["paneDirection"].click()
        app.menuItems["新建预览面板"].click()
        XCTAssertTrue(window.staticTexts["sourceDecodeError"].waitForExistence(timeout: 6))
        let edit = window.buttons["editText"]
        XCTAssertFalse(edit.exists)
        window.descendants(matching: .any)["sourceEncoding"].firstMatch.click()
        app.menuItems["ISO-8859-1"].click()
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        edit.click()
        let body = app.textViews["textEditBody"]
        XCTAssertTrue(body.waitForExistence(timeout: 6))
        XCTAssertEqual(body.value as? String, original)
        body.click()
        body.typeKey(.upArrow, modifierFlags: .command)
        body.typeText("Updated ")
        XCTAssertEqual(body.value as? String, "Updated " + original)
        body.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["继续编辑"].waitForExistence(timeout: 4), app.debugDescription)
        app.buttons["action-button-1"].click()
        if !body.waitForNonExistence(timeout: 3), app.staticTexts["文本已保存"].exists {
            app.buttons["好"].firstMatch.click()
        }
        XCTAssertTrue(body.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: file), Data("Updated ".utf8) + bytes)
        let preview = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Updated Café")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 6), window.debugDescription)
        captureWindow(window, named: "T239 预览面板沿用 ISO-8859-1 并保留混合换行")
        edit.click()
        XCTAssertTrue(body.waitForExistence(timeout: 6))
        XCTAssertEqual(body.value as? String, "Updated " + original)
        app.buttons["textEditClose"].click()
        XCTAssertTrue(body.waitForNonExistence(timeout: 4))
    }
}
