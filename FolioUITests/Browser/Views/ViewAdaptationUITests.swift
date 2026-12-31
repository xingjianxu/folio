import XCTest

@MainActor
final class ViewAdaptationUITests: XCTestCase {
    private func chooseView(_ item: String, in app: XCUIApplication) {
        let menu = app.windows.firstMatch.menuButtons["browserViewMenu"]
        XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        menu.click()
        app.menuItems[item].click()
    }

    private func openTemplates(in app: XCUIApplication) {
        chooseView("自动适配视图…", in: app)
        let open = app.buttons["manageViewTemplates"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        open.click()
        XCTAssertTrue(app.buttons["finishViewTemplates"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testViewTemplateExportReimportAndDuplicateProtection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        openTemplates(in: app)
        let name = app.textFields["viewTemplateName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), app.debugDescription)
        name.click()
        name.typeText("Exchange")
        app.checkBoxes["viewTemplateField.标准列"].click()
        app.buttons["createViewTemplate"].click()
        app.buttons["导出…"].click()
        app.selectPath(fixture.root, confirm: "导出")
        let url = fixture.root.appending(path: "Exchange.json")
        expectation(for: NSPredicate { _, _ in FileManager.default.fileExists(atPath: url.path) }, evaluatedWith: app)
        waitForExpectations(timeout: 6)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["template", "version"])
        let payload = try XCTUnwrap(json["template"] as? [String: Any])
        let fields = try XCTUnwrap(payload["fields"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["kind", "sort", "group"])
        app.buttons["删除模板…"].click()
        app.buttons["删除"].firstMatch.click()
        let bind = app.buttons["bindViewTemplate"]
        XCTAssertTrue(bind.wait(for: \.isEnabled, toEqual: false, timeout: 5), app.debugDescription)
        for _ in 0..<2 {
            app.buttons["导入…"].click()
            app.selectPath(url, confirm: "导入视图模板")
            XCTAssertTrue(bind.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(app.staticTexts["视图模板已存在。"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let broken = fixture.root.appending(path: "broken.json")
        try Data("{}".utf8).write(to: broken)
        app.buttons["导入…"].click()
        app.selectPath(broken, confirm: "导入视图模板")
        XCTAssertTrue(app.staticTexts["视图模板格式或设置无效。"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(bind.isEnabled)
    }

    func testCustomTemplateBindsToChildrenAndClearsWithoutGlobalAdaptation() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Photos")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let file = child.appending(path: "A.txt")
        try Data("original".utf8).write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Photos"]
        let tile = window.buttons["gridItem.Photos"]
        func finish() {
            app.buttons["finishViewTemplates"].click()
            let done = app.buttons["finishViewAdaptation"]
            XCTAssertTrue(done.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
            done.click()
        }
        XCTAssertTrue(folder.waitForExistence(timeout: 8), app.debugDescription)
        chooseView("图标网格", in: app)
        XCTAssertTrue(tile.waitForExistence(timeout: 5), app.debugDescription)
        openTemplates(in: app)
        let name = app.textFields["viewTemplateName"]
        name.click()
        name.typeText("Proof")
        app.buttons["createViewTemplate"].click()
        let bind = app.buttons["bindViewTemplate"]
        XCTAssertTrue(bind.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        finish()
        chooseView("列表", in: app)
        XCTAssertTrue(folder.waitForExistence(timeout: 5), app.debugDescription)
        openTemplates(in: app)
        app.popUpButtons["viewTemplateSelection"].click()
        app.menuItems["Proof"].click()
        bind.click()
        let clear = app.buttons["clearViewTemplateRule"]
        XCTAssertTrue(clear.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        finish()
        XCTAssertTrue(tile.waitForExistence(timeout: 5), app.debugDescription)
        tile.doubleClick()
        XCTAssertTrue(window.buttons["gridItem.A.txt"].waitForExistence(timeout: 5), app.debugDescription)
        openTemplates(in: app)
        XCTAssertFalse(clear.isEnabled)
        XCTAssertEqual(app.popUpButtons["viewTemplateSelection"].value as? String, "Proof")
        finish()
        window.buttons["goBack"].click()
        XCTAssertTrue(tile.waitForExistence(timeout: 5), app.debugDescription)
        openTemplates(in: app)
        clear.click()
        XCTAssertTrue(clear.wait(for: \.isEnabled, toEqual: false, timeout: 5), app.debugDescription)
        app.buttons["删除模板…"].click()
        app.buttons["删除"].firstMatch.click()
        XCTAssertTrue(bind.wait(for: \.isEnabled, toEqual: false, timeout: 5), app.debugDescription)
        finish()
        XCTAssertTrue(folder.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
    }

    func testGlobalTemplateAndDirectoryOptOutPreserveManualOrder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["A.JPG", "B.png"] {
            try Data(name.utf8).write(to: folder.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let photos = window.outlineRows.staticTexts["Photos"]
        let first = window.outlineRows.staticTexts["A.JPG"]
        let last = window.outlineRows.staticTexts["B.png"]
        let kind = window.outlineRows.staticTexts["JPG"]
        let size = window.fileHeader("大小")
        let done = app.buttons["finishViewAdaptation"]
        func editSettings() {
            let menu = window.menuButtons["browserViewMenu"]
            XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            menu.click()
            app.menuItems["自动适配视图…"].click()
            XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(photos.waitForExistence(timeout: 8))
        photos.doubleClick()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(kind.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(size.waitForExistence(timeout: 3), window.debugDescription)
        reverseNameSort(in: app)
        expectation(for: NSPredicate { _, _ in first.frame.midY > last.frame.midY }, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        editSettings()
        app.descendants(matching: .any)["adaptViewsGlobally"].firstMatch.click()
        app.popUpButtons["adaptTemplate.images"].click()
        app.menuItems["文档列表"].click()
        let settings = XCTAttachment(screenshot: app.screenshot())
        settings.name = "T204 图片目录使用指定的文档列表"
        settings.lifetime = .keepAlways
        add(settings)
        done.click()
        XCTAssertTrue(kind.waitForNonExistence(timeout: 4))
        XCTAssertFalse(size.exists)
        XCTAssertGreaterThan(first.frame.midY, last.frame.midY)
        captureWindow(window, named: "T204 指定模板保留手动逆序")
        editSettings()
        app.popUpButtons["adaptCurrentDirectory"].click()
        app.menuItems["关闭"].click()
        done.click()
        XCTAssertTrue(kind.waitForExistence(timeout: 4))
        window.buttons["goBack"].click()
        XCTAssertTrue(photos.waitForExistence(timeout: 5))
        photos.doubleClick()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(kind.exists && size.exists)
        XCTAssertGreaterThan(first.frame.midY, last.frame.midY)
        captureWindow(window, named: "T204 当前目录关闭后重访保持普通列表")
        for name in ["A.JPG", "B.png"] {
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: name)), Data(name.utf8))
        }
    }
}
