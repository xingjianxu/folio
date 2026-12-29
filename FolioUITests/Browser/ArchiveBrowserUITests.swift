import AppKit
import XCTest

@MainActor
final class ArchiveBrowserUITests: XCTestCase {
    private func create(_ fixture: LiveBrowserFixture, readOnly: Bool = false) throws {
        let folder = fixture.root.appending(path: "Notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["Blue.txt", "Amber.txt"] {
            try Data("Preview \(name)".utf8).write(to: folder.appending(path: name))
        }
        let tool = Process()
        tool.currentDirectoryURL = fixture.root
        tool.executableURL = URL(fileURLWithPath: readOnly ? "/usr/bin/tar" : "/usr/bin/zip")
        tool.arguments = readOnly ? ["-cf", "Fixture/Sample.tar", "Notes"] : ["-qr", "Fixture/Sample.zip", "Notes"]
        try tool.run()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus, 0)
    }

    func testBrowseFilterPreviewExtractAndReveal() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try create(fixture)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Sample.zip"].waitForExistence(timeout: 8))
        rows["Sample.zip"].doubleClick()
        XCTAssertTrue(rows["Notes"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(window.buttons["statusTagRules"].isEnabled)
        XCTAssertTrue(window.descendants(matching: .any)["archiveEdit"].exists)
        rows["Notes"].doubleClick()
        XCTAssertTrue(rows["Amber.txt"].waitForExistence(timeout: 5), app.debugDescription)
        let field = window.textFields["archiveFilter"]
        field.click()
        field.typeText("Blue")
        XCTAssertTrue(rows["Amber.txt"].waitForNonExistence(timeout: 5))
        captureWindow(window, named: "ZIP 子目录过滤")
        rows["Blue.txt"].doubleClick()
        XCTAssertTrue(app.staticTexts["Preview Blue.txt"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "校验后的成员预览")
        let previewHeight = window.sheets.firstMatch.frame.height
        XCTAssertGreaterThan(previewHeight, 226)
        app.buttons["cancelArchive"].click()
        XCTAssertTrue(window.sheets.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "Blue")
        rows["Blue.txt"].doubleClick()
        XCTAssertTrue(app.staticTexts["Preview Blue.txt"].waitForExistence(timeout: 5))
        XCTAssertEqual(window.sheets.firstMatch.frame.height, previewHeight, accuracy: 1)
        app.buttons["cancelArchive"].click()
        rows["Blue.txt"].click()
        window.buttons["extractSelection"].click()
        let confirm = app.buttons["confirmArchive"]
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        captureWindow(window, named: "提取单个成员")
        confirm.click()
        let extracted = window.outlines["源面板文件列表"].outlineRows.containing(.staticText, identifier: "Blue.txt").firstMatch
        XCTAssertTrue(extracted.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(window.buttons["statusTagRules"].wait(for: \.isEnabled, toEqual: true, timeout: 4))
        captureWindow(window, named: "成功后选中提取文件")
        XCTAssertEqual(try String(contentsOf: fixture.directory.appending(path: "Blue.txt"), encoding: .utf8), "Preview Blue.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appending(path: "Amber.txt").path))
    }

    func testNestedReadOnlyPreviewAndBreadcrumbReturn() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try create(fixture)
        let tool = Process()
        tool.currentDirectoryURL = fixture.directory
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        tool.arguments = ["-q", "Outer.zip", "Sample.zip"]
        try tool.run()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus, 0)
        try FileManager.default.removeItem(at: fixture.directory.appending(path: "Sample.zip"))
        let outer = fixture.directory.appending(path: "Outer.zip")
        let before = try Data(contentsOf: outer)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Outer.zip"].waitForExistence(timeout: 8))
        rows["Outer.zip"].doubleClick()
        XCTAssertTrue(rows["Sample.zip"].waitForExistence(timeout: 5), app.debugDescription)
        let field = window.textFields["archiveFilter"]
        field.click()
        field.typeText("Sample")
        rows["Sample.zip"].doubleClick()
        XCTAssertTrue(rows["Notes"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(window.descendants(matching: .any)["archiveEdit"].exists)
        rows["Notes"].doubleClick()
        XCTAssertTrue(rows["Blue.txt"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "内层 ZIP 只读目录与面包屑")
        rows["Blue.txt"].doubleClick()
        XCTAssertTrue(app.staticTexts["Preview Blue.txt"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "内层文本成员预览")
        app.buttons["cancelArchive"].click()
        window.buttons["archiveBreadcrumb.0"].click()
        let row = window.outlineRows.containing(.staticText, identifier: "Sample.zip").firstMatch
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertEqual(field.value as? String, "Sample")
        XCTAssertTrue(window.descendants(matching: .any)["archiveEdit"].exists)
        captureWindow(window, named: "返回外层并恢复过滤与选择")
        XCTAssertEqual(try Data(contentsOf: outer), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path), ["Outer.zip"])
    }

    func testReadOnlyAndCancelPassword() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try create(fixture, readOnly: true)
        // A transient random key created this tiny AES-256 ZIP. No key is needed to test cancellation.
        let bytes = try XCTUnwrap(Data(base64Encoded: "UEsDBBQACQBjAAAAAAAAAAAAAAAAAAAAAAAKAAsASGlkZGVuLnR4dAGZBwACAEFFAwgAwd2zIjmipBPUNrA+PhBubxhf/qj6yarHLj0HoBaXKgfASIOJ84Cb6yzVUEsHCAAAAAAqAAAABgAAAFBLAQIUABQACQBjAAAAAAAAAAAAKgAAAAYAAAAKAAsAAAAAAAAAAAAAAAAAAABIaWRkZW4udHh0AZkHAAIAQUUDCABQSwUGAAAAAAEAAQBDAAAAbQAAAAAA"))
        let source = fixture.directory.appending(path: "Locked.zip")
        try bytes.write(to: source)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Sample.tar"].waitForExistence(timeout: 8))
        rows["Sample.tar"].doubleClick()
        XCTAssertTrue(rows["Notes"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(window.descendants(matching: .any)["archiveEdit"].exists)
        captureWindow(window, named: "只读 tar 仍可解压")
        window.buttons["closeArchive"].click()
        rows["Locked.zip"].doubleClick()
        XCTAssertTrue(rows["Hidden.txt"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(window.descendants(matching: .any)["archiveEdit"].exists)
        window.buttons["extractArchive"].click()
        XCTAssertTrue(app.secureTextFields["archivePassword"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["confirmArchive"].isEnabled)
        captureWindow(window, named: "加密包等待密码")
        app.buttons["cancelArchive"].click()
        XCTAssertTrue(rows["Hidden.txt"].exists)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted(),
                       ["Locked.zip", "Sample.tar"])
        captureWindow(window, named: "取消输入后返回未改动的包")
    }

    func testDragInAndOutAcrossPanes() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try create(fixture)
        let destination = fixture.directory.appending(path: "Output")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let input = fixture.directory.appending(path: "More.txt")
        try Data("A new member".utf8).write(to: input)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlines["源面板文件列表"].outlineRows.staticTexts
        XCTAssertTrue(rows["Sample.zip"].waitForExistence(timeout: 8), window.debugDescription)
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(window.outlines["目标面板文件列表"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(rows["Sample.zip"].wait(for: \.isHittable, toEqual: true, timeout: 5), window.debugDescription)
        rows["Sample.zip"].doubleClick()
        let members = window.outlines["压缩包成员"].outlineRows.staticTexts
        XCTAssertTrue(members["Notes"].waitForExistence(timeout: 5), app.debugDescription)
        func drag(_ source: XCUIElement, to target: XCUIElement) {
            let center = CGVector(dx: 0.5, dy: 0.5)
            source.coordinate(withNormalizedOffset: center).click(
                forDuration: 0.2, thenDragTo: target.coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.6
            )
        }
        let other = window.outlineRows.staticTexts
        drag(other["More.txt"], to: members["Notes"])
        let confirm = app.buttons["confirmArchive"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(window, named: "拖入时显示目标目录和原文件")
        confirm.click()
        XCTAssertTrue(members["More.txt"].waitForExistence(timeout: 8), app.debugDescription)
        let handle = window.descendants(matching: .any)["archiveDrag.More.txt"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 3), app.debugDescription)
        captureWindow(window, named: "重打包后列出新增文件")
        drag(handle, to: other["Output"])
        XCTAssertTrue(confirm.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(app.staticTexts["archiveTarget"].value as? String, destination.path)
        captureWindow(window, named: "拖出时核对提取目的地")
        confirm.click()
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "More.txt")
            .allElementsBoundByIndex.contains(where: { $0.exists }))
        let copied = destination.appending(path: "More.txt")
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: copied.path) {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertEqual(try Data(contentsOf: copied), try Data(contentsOf: input))
    }

    func testCompressionOptionsAndQuickCreate() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let input = fixture.directory.appending(path: "Brief.txt")
        try Data("Hello ZIP".utf8).write(to: input)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Brief.txt"].waitForExistence(timeout: 8))
        rows["Brief.txt"].click()
        func menu(_ name: String) {
            window.descendants(matching: .any)["paneDirection"].click()
            window.menuItems["压缩包"].hover()
            let action = window.menuItems[name]
            XCTAssertTrue(action.waitForExistence(timeout: 4), app.debugDescription)
            action.click()
        }
        menu("自定义压缩…")
        let encrypt = app.checkBoxes["archiveEncrypt"]
        XCTAssertTrue(encrypt.waitForExistence(timeout: 5), app.debugDescription)
        encrypt.click()
        XCTAssertTrue(app.secureTextFields["archivePassword"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["confirmArchive"].isEnabled)
        captureWindow(window, named: "自定义压缩选项")
        app.buttons["cancelArchive"].click()
        XCTAssertFalse(rows["Brief.txt.zip"].exists)
        menu("快速压缩为 ZIP")
        XCTAssertTrue(rows["Brief.txt.zip"].waitForExistence(timeout: 6), app.debugDescription)
        rows["Brief.txt.zip"].doubleClick()
        XCTAssertTrue(window.outlines["压缩包成员"].staticTexts["Brief.txt"].waitForExistence(timeout: 5))
        captureWindow(window, named: "快速压缩后重新列举")
        XCTAssertEqual(try String(contentsOf: input, encoding: .utf8), "Hello ZIP")
    }

    func testPromiseExtractsToFinder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try create(fixture)
        let output = fixture.root.appending(path: "ArchiveOutput-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let marker = output.appending(path: "Marker.txt")
        try Data().write(to: marker)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Sample.zip"].waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 520)
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        defer { app.activate(); resizeWindow(window, toWidth: 720) }
        rows["Sample.zip"].doubleClick()
        XCTAssertTrue(rows["Notes"].waitForExistence(timeout: 5))
        rows["Notes"].doubleClick()
        let handle = window.descendants(matching: .any)["archiveDrag.Blue.txt"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        NSWorkspace.shared.activateFileViewerSelecting([marker])
        let panel = finder.windows[output.lastPathComponent]
        XCTAssertTrue(panel.waitForExistence(timeout: 6))
        defer { if panel.exists { panel.buttons[XCUIIdentifierCloseWindow].click() } }
        finder.typeKey("2", modifierFlags: .command)
        let corner = panel.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 96, dy: 6))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(
            CGVector(dx: 520 - panel.frame.minX, dy: 130 - panel.frame.minY)
        ))
        app.activate()
        captureWindow(window, named: "窄窗口拖出成员")
        let blank = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click(
            forDuration: 0.2, thenDragTo: blank, withVelocity: .slow, thenHoldForDuration: 1.5
        )
        let result = panel.textFields.matching(NSPredicate(format: "value BEGINSWITH 'Blue'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 7), panel.debugDescription)
        captureWindow(panel, named: "访达收到已校验的提取文件")
        XCTAssertEqual(try String(contentsOf: output.appending(path: "Blue.txt"), encoding: .utf8), "Preview Blue.txt")
    }
}

extension ArchiveBrowserUITests {
    func testCreateSevenZipFromContextMenuAndChangeZIPEncoding() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try create(fixture)
        try Data("Seven".utf8).write(to: fixture.directory.appending(path: "资料.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let input = rows["资料.txt"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.rightClick()
        window.menuItems["压缩"].hover()
        window.menuItems["自定义压缩…"].click()
        let format = app.popUpButtons["archiveFormat"]
        XCTAssertTrue(format.waitForExistence(timeout: 5), app.debugDescription)
        format.click()
        app.menuItems["7z"].click()
        XCTAssertEqual(app.textFields["archiveFilename"].value as? String, "资料.txt.7z")
        XCTAssertFalse(app.checkBoxes["archiveEncryptNames"].isEnabled)
        app.buttons["confirmArchive"].click()
        XCTAssertTrue(rows["资料.txt.7z"].waitForExistence(timeout: 8), app.debugDescription)
        rows["资料.txt.7z"].doubleClick()
        XCTAssertTrue(window.outlines["压缩包成员"].staticTexts["资料.txt"].waitForExistence(timeout: 5))
        window.buttons["closeArchive"].click()
        XCTAssertTrue(rows["Sample.zip"].waitForExistence(timeout: 5))
        rows["Sample.zip"].doubleClick()
        let picker = window.popUpButtons["archiveEncoding"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), app.debugDescription)
        picker.click()
        app.menuItems["CP437"].click()
        let status = window.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "CP437", "CP437")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(rows["Notes"].exists)
    }
}
