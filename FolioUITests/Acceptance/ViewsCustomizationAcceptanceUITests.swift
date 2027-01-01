import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class ViewsCustomizationAcceptanceUITests: XCTestCase {
    func testProjectStatusSelectionAndReadOnlyFilesAcrossViewsAndTheme() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let draft = fixture.directory.appending(path: "Draft.txt")
        let locked = fixture.directory.appending(path: "Locked.txt")
        try Data("Draft".utf8).write(to: draft)
        try Data("Locked".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: locked.path)
        try fixture.start()
        try fixture.seedBoardProject()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let name = window.outlineRows.staticTexts["Draft.txt"]
        let row = window.outlineRows.containing(.staticText, identifier: "Draft.txt").firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        // The simulated desktop can retain a previous right-hand window's
        // origin. With one window this command aligns it to the left edge.
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }

        let project = window.buttons["sidebar.collection.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]
        XCTAssertTrue(project.waitForExistence(timeout: 6))
        for item in ["Draft.txt", "Locked.txt"] {
            drag(window.outlineRows.staticTexts[item], to: project)
        }
        // The AppKit drop surface overlays the collection's accessibility button.
        project.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(window.buttons["collectionEditRule"].waitForExistence(timeout: 6))
        XCTAssertTrue(window.outlineRows.staticTexts["Locked.txt"].waitForExistence(timeout: 6))
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        name.click()
        checkCommandShortcut(in: app)
        choose("看板", in: app)
        let editable = window.buttons["boardCard.Draft.txt"]
        let protected = window.buttons["boardCard.Locked.txt"]
        XCTAssertTrue(protected.waitForExistence(timeout: 6), window.debugDescription)
        protected.click()
        app.typeKey(.rightArrow, modifierFlags: .option)
        drag(protected, to: window.staticTexts["待审"])
        editable.click()
        app.typeKey(.rightArrow, modifierFlags: .option)
        expect("待审", on: editable)
        expect("未设置", on: protected)
        captureWindow(window, named: "T258 仅可写的项目成员移入待审")
        choose("列表", in: app)
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 6))
        XCTAssertTrue(row.staticTexts["待审"].waitForExistence(timeout: 6))
        let inspector = window.toolbars.buttons["toggleInspector"]
        inspector.click()
        let status = window.descendants(matching: .any)["inspectorAttrSelect.project.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 6), window.debugDescription)
        expect("待审", on: status)
        status.click()
        app.menuItems["定稿"].click()
        expect("定稿", on: status)
        captureWindow(window, named: "T258 检查器将同一成员改为定稿")
        inspector.click()
        XCTAssertTrue(row.staticTexts["定稿"].waitForExistence(timeout: 6))
        app.typeKey(",", modifierFlags: .command)
        let preferences = app.settingsWindow
        XCTAssertTrue(preferences.waitForExistence(timeout: 6))
        preferences.selectSettingsPage("外观")
        let mode = preferences.buttons["appearance.mode.dark"]
        XCTAssertTrue(mode.waitForExistence(timeout: 6))
        mode.click()
        expect("已选中", on: mode)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(preferences.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.isSelected)
        name.click()
        checkCommandShortcut(in: app)
        captureWindow(window, named: "T258 深色主题下的定稿与选区")

        window.outlineRows.staticTexts["Locked.txt"].click()
        choose("画廊", in: app)
        let edit = window.buttons["editText"]
        XCTAssertTrue(window.textViews.matching(NSPredicate(format: "value == 'Locked'")).firstMatch
            .waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertFalse(edit.exists)
        captureWindow(window, named: "T258 同一只读文件无法进入编辑")
        window.buttons["gridItem.Draft.txt"].click()
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        edit.click()
        let body = app.textViews["textEditBody"]
        XCTAssertTrue(body.waitForExistence(timeout: 6))
        XCTAssertEqual(body.value as? String, "Draft")
        body.click()
        body.typeKey("a", modifierFlags: .command)
        body.typeText("Final")
        app.buttons["textEditSave"].click()
        if !body.waitForNonExistence(timeout: 3), app.staticTexts["文本已保存"].exists {
            app.buttons["好"].firstMatch.click()
        }
        XCTAssertTrue(body.waitForNonExistence(timeout: 6))
        XCTAssertTrue(window.textViews.matching(NSPredicate(format: "value == 'Final'")).firstMatch
            .waitForExistence(timeout: 6))
        captureWindow(window, named: "T258 显式保存后回到预览")
        choose("看板", in: app)
        expect("定稿", on: editable)
        expect("未设置", on: protected)
        captureWindow(window, named: "T258 编辑后项目状态不变")
        XCTAssertEqual(try Data(contentsOf: draft), Data("Final".utf8))
        XCTAssertEqual(try Data(contentsOf: locked), Data("Locked".utf8))
    }

    private func checkCommandShortcut(in app: XCUIApplication) {
        app.typeKey("p", modifierFlags: [.command, .shift])
        let query = app.textFields["commandQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    }

    private func drag(_ source: XCUIElement, to target: XCUIElement) {
        let center = CGVector(dx: 0.5, dy: 0.5)
        source.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.3, thenDragTo: target.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.6
        )
    }

    private func choose(_ title: String, in app: XCUIApplication) {
        let menu = app.windows.firstMatch.menuButtons["browserViewMenu"]
        XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        menu.click()
        app.menuItems[title].click()
    }

    private func expect(_ value: String, on element: XCUIElement, line: UInt = #line) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expected = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 6), .completed, element.debugDescription, line: line)
    }

    func testTwoWindowsReadSameThumbnailAcrossMenuExit() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        addTeardownBlock { @MainActor in fixture.cleanUp() }
        let photo = fixture.directory.appending(path: "Blue.png")
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(photo as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        try fixture.start()
        let app = fixture.launch(arguments: ["--test-menu-bar", "-FolioTestWindowSizes"])
        let menu = app
        addTeardownBlock { @MainActor in
            app.terminate()
        }
        let windows = app.windows.containing(.button, identifier: "toggleSplitPane")
        let main = windows.firstMatch
        XCTAssertTrue(main.outlineRows.staticTexts["Blue.png"].waitForExistence(timeout: 8))
        resizeWindow(main, toWidth: 720)
        let listThumbnail = try fixture.waitForThumbnail()
        choose("图标网格", in: app)
        XCTAssertTrue(main.buttons["gridItem.Blue.png"].waitForExistence(timeout: 6))
        let files = FileManager.default
        let gridThumbnail = try fixture.waitForThumbnail(after: [listThumbnail])
        let path = gridThumbnail.path
        let file = try files.attributesOfItem(atPath: path)
        let inode = try XCTUnwrap(file[.systemFileNumber] as? NSNumber)
        captureWindow(main, named: "T258 第一个窗口生成缩略图")

        XCTAssertTrue(menu.statusItems.firstMatch.waitForExistence(timeout: 6), "未找到菜单栏图标")
        menu.statusItems.firstMatch.click()
        XCTAssertTrue(menu.buttons["关闭菜单栏"].waitForExistence(timeout: 6))
        menu.buttons["关闭菜单栏"].click()
        XCTAssertTrue(menu.statusItems.firstMatch.waitForNonExistence(timeout: 6))
        try Data("after".utf8).write(to: fixture.directory.appending(path: "After.txt"))
        app.activate()
        XCTAssertTrue(main.buttons["gridItem.After.txt"].waitForExistence(timeout: 8), "首窗未收到新增文件")
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        let accessed = try XCTUnwrap(files.attributesOfItem(atPath: path)[.modificationDate] as? Date)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(windows.element(boundBy: 1).waitForExistence(timeout: 6), "未找到第二个主窗口")
        XCTAssertEqual(windows.count, 2)
        let second = windows.element(boundBy: 0)
        if second.outlineRows.staticTexts["After.txt"].waitForExistence(timeout: 4) {
            choose("图标网格", in: app)
        }
        for index in 0...1 {
            let window = windows.element(boundBy: index)
            XCTAssertTrue(window.buttons["gridItem.After.txt"].waitForExistence(timeout: 6), "窗口 \(index) 缺少新增文件")
            XCTAssertTrue(window.buttons["gridItem.Blue.png"].exists, "窗口 \(index) 缺少图片")
        }
        // Each authorized cache hit refreshes the entry's modification date.
        expectation(for: NSPredicate { _, _ in
            guard let attributes = try? files.attributesOfItem(atPath: path),
                  let date = attributes[.modificationDate] as? Date else { return false }
            return date > accessed
        }, evaluatedWith: app)
        waitForExpectations(timeout: 8)
        XCTAssertEqual(try fixture.thumbnailEntries(), [listThumbnail, gridThumbnail])
        XCTAssertEqual(try files.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber, inode)
        XCTAssertFalse(menu.statusItems.firstMatch.exists)
        captureWindow(second, named: "T258 关闭菜单栏后第二窗口复用同一缩略图")
    }
}
