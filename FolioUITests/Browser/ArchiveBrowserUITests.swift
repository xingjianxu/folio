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

    func testRenameWritableMemberInline() throws {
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
        XCTAssertTrue(rows["Notes"].waitForExistence(timeout: 5))
        rows["Notes"].click()
        app.typeKey(.F2, modifierFlags: [])
        let field = window.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertTrue(window.staticTexts["将校验并重新打包，原有注释和扩展字段可能丢失。"].exists)
        XCTAssertEqual(window.sheets.count, 0)
        app.typeText("Renamed")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(rows["Renamed"].waitForExistence(timeout: 8), window.debugDescription)
        rows["Renamed"].doubleClick()
        XCTAssertTrue(rows["Blue.txt"].waitForExistence(timeout: 5))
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
        try dragAcrossPanes(grid: false)
    }

    func testGridMemberMenuAndDragAcrossPanes() throws {
        try dragAcrossPanes(grid: true)
    }

    private func dragAcrossPanes(grid: Bool) throws {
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
        // Activating the other pane can move the archive breadcrumb to its
        // own line. Resolve both drop coordinates after this layout change.
        other["More.txt"].click()
        let local = window.outlines["源面板文件列表"].outlineRows.staticTexts["More.txt"]
        XCTAssertTrue(local.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(members["Notes"].wait(for: \.isHittable, toEqual: true, timeout: 4))
        let confirm = app.buttons["confirmArchive"]
        if !grid {
            let header = window.outlines["压缩包成员"].buttons["名称"].firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 4))
            drag(local, to: header)
            XCTAssertFalse(confirm.waitForExistence(timeout: 1), "表头不能接收拖入的文件")
        }
        drag(local, to: members["Notes"])
        XCTAssertTrue(confirm.waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(window, named: "拖入时显示目标目录和原文件")
        confirm.click()
        XCTAssertTrue(members["More.txt"].waitForExistence(timeout: 8), app.debugDescription)
        let handle: XCUIElement
        if grid {
            let frame = window.outlines["压缩包成员"].frame
            let menu = try XCTUnwrap(window.menuButtons.matching(identifier: "browserViewMenu").allElementsBoundByIndex
                .first { (frame.minX...frame.maxX).contains($0.frame.midX) })
            menu.click()
            app.menuItems["图标网格"].click()
            handle = window.buttons["gridItem.More.txt"]
        } else {
            handle = members["More.txt"]
        }
        XCTAssertTrue(handle.wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription)
        handle.rightClick()
        XCTAssertTrue(app.menuItems["提取所选…"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.menuItems["重命名成员…"].exists)
        XCTAssertFalse(window.menuItems["打开方式"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.menuItems["提取所选…"].waitForNonExistence(timeout: 3))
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
        let handle = rows["Blue.txt"]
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
    func testQuickZIPCopiesTheClickedFileAndTheSelectionWithoutNavigating() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let downloads = fixture.data.appending(path: "Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        let target = fixture.directory.appending(path: "Output")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        for name in ["A.txt", "B.txt", "报告.pdf"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let output = rows.staticTexts["Output"]
        XCTAssertTrue(output.waitForExistence(timeout: 8))
        output.doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        let first = rows.containing(.staticText, identifier: "A.txt").firstMatch
        let second = rows.containing(.staticText, identifier: "B.txt").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        XCUIElement.perform(withKeyModifiers: .command) { second.click() }
        XCTAssertTrue(first.isSelected && second.isSelected)

        for (row, name) in [("报告.pdf", "报告.pdf.zip"), ("B.txt", "Archive.zip")] {
            rows.staticTexts[row].rightClick()
            XCTAssertTrue(window.menuItems["压缩选项"].exists)
            window.menuItems["压缩"].click()
            XCTAssertTrue(window.staticTexts["已压缩并复制“\(name)”"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(first.isSelected && second.isSelected)
            XCTAssertFalse(rows.staticTexts[name].exists)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
            let saved = downloads.appending(path: name)
            let copied = try XCTUnwrap(NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL])
            XCTAssertEqual(copied.map(\.path), [saved.path])
            XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
        }
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(rows.staticTexts["Archive.zip"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Archive.zip")),
                       try Data(contentsOf: downloads.appending(path: "Archive.zip")))
        rows.staticTexts["Archive.zip"].doubleClick()
        let members = window.outlines["压缩包成员"].staticTexts
        XCTAssertTrue(members["A.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(members["B.txt"].exists)
        XCTAssertFalse(members["报告.pdf"].exists)
    }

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
        window.menuItems["压缩选项"].hover()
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

extension ArchiveBrowserUITests {
    func testSharedMemberViewsKeyboardAndHistory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try create(fixture)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let archive = window.outlineRows.staticTexts["Sample.zip"]
        XCTAssertTrue(archive.waitForExistence(timeout: 8))
        archive.doubleClick()
        let members = window.outlines["压缩包成员"]
        let notes = members.staticTexts["Notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5), window.debugDescription)
        notes.click()
        app.typeKey(.downArrow, modifierFlags: .command)
        let blue = members.staticTexts["Blue.txt"]
        let amber = members.staticTexts["Amber.txt"]
        XCTAssertTrue(blue.waitForExistence(timeout: 5), window.debugDescription)
        blue.click()
        app.typeText("amb")
        XCTAssertTrue(blue.waitForNonExistence(timeout: 4), window.debugDescription)
        XCTAssertTrue(amber.exists)
        app.typeKey(.escape, modifierFlags: [])
        let selected = members.outlineRows.containing(.staticText, identifier: "Blue.txt").firstMatch
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 4), window.debugDescription)
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Preview Blue.txt"].waitForExistence(timeout: 4), app.debugDescription)
        app.buttons["cancelArchive"].click()
        XCTAssertTrue(window.sheets.firstMatch.waitForNonExistence(timeout: 3))
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(notes.waitForExistence(timeout: 4))
        app.typeKey("]", modifierFlags: .command)
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 4), window.debugDescription)
        let menu = window.menuButtons["browserViewMenu"]
        for view in ["图标网格", "紧凑排列", "瀑布流", "画廊"] {
            menu.click()
            app.menuItems[view].click()
            let tile = window.buttons["gridItem.Blue.txt"]
            XCTAssertTrue(tile.wait(for: \.isSelected, toEqual: true, timeout: 4), view + window.debugDescription)
            if view == "画廊" {
                XCTAssertTrue(window.staticTexts["Preview Blue.txt"].waitForExistence(timeout: 4))
            }
            tile.rightClick()
            XCTAssertTrue(app.menuItems["提取所选…"].waitForExistence(timeout: 3), view)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(app.menuItems["提取所选…"].waitForNonExistence(timeout: 3))
        }
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 4))
        menu.click()
        app.menuItems["列表列设置…"].click()
        XCTAssertTrue(app.buttons["saveListColumns"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.fileHeader("访问时间").exists)
        XCTAssertFalse(app.fileHeader("压缩后大小").exists)
        app.buttons["saveListColumns"].click()
        members.buttons["名称"].rightClick()
        XCTAssertFalse(window.menuItems["属性列"].exists)
        window.menuItems["压缩后大小"].click()
        XCTAssertTrue(app.fileHeader("压缩后大小").waitForExistence(timeout: 3))
        window.buttons["closeArchive"].click()
        XCTAssertTrue(archive.waitForExistence(timeout: 4))
        archive.doubleClick()
        XCTAssertTrue(app.fileHeader("访问时间").waitForExistence(timeout: 5))
        XCTAssertFalse(app.fileHeader("压缩后大小").exists)
    }
}

extension ArchiveBrowserUITests {
    func testCheckedMembersStaySeparateFromPreviewFocus() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try create(fixture)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let zip = rows.staticTexts["Sample.zip"]
        XCTAssertTrue(zip.waitForExistence(timeout: 8))
        zip.doubleClick()
        let notes = rows.staticTexts["Notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 4))
        notes.doubleClick()
        let blue = rows.staticTexts["Blue.txt"]
        XCTAssertTrue(blue.waitForExistence(timeout: 4))
        window.buttons["checkboxSelection"].click()
        let amber = rows.checkBoxes["checkItem.Amber.txt"]
        XCTAssertTrue(amber.waitForExistence(timeout: 4))
        amber.click()
        blue.click()
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Preview Blue.txt"].waitForExistence(timeout: 4))
        app.buttons["cancelArchive"].click()
        XCTAssertTrue(window.sheets.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(amber.value as? Int, 1)
        XCTAssertEqual(rows.checkBoxes["checkItem.Blue.txt"].value as? Int, 0)
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems.matching(identifier: "选择模式").firstMatch.hover()
        app.menuBars.menuItems["专业选择"].click()
        XCTAssertTrue(rows.images["selectionMark.Blue.txt"].waitForExistence(timeout: 4))
        blue.click()
        app.typeKey(.space, modifierFlags: [])
        let summary = window.staticTexts["browserSummary"]
        let values = try fixture.directory.resourceValues(forKeys: [.volumeTotalCapacityKey])
        let total = Int64(try XCTUnwrap(values.volumeTotalCapacity)).formatted(.byteCount(style: .file))
        let text = try XCTUnwrap(summary.value as? String)
        XCTAssertTrue(text.hasSuffix(" / " + total), text)
        summary.assertBrowserCounts("共 2 项 · 已选 2 项目")
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.space, modifierFlags: .shift)
        XCTAssertTrue(app.staticTexts["Preview Amber.txt"].waitForExistence(timeout: 4), app.debugDescription)
        app.buttons["cancelArchive"].click()
        XCTAssertTrue(window.sheets.firstMatch.waitForNonExistence(timeout: 3))
        summary.assertBrowserCounts("共 2 项 · 已选 2 项目")
    }

    func testBrowseISOReadOnlyPreviewAndExtract() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let stage = fixture.root.appending(path: "ISOStage")
        let notes = stage.appending(path: "Notes")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        for name in ["Blue.txt", "Amber.txt"] {
            try Data("ISO Preview \(name)".utf8).write(to: notes.appending(path: name))
        }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        tool.arguments = ["makehybrid", "-iso", "-joliet", "-udf", "-o",
                          fixture.directory.appending(path: "Sample.iso").path, stage.path]
        try tool.run()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus, 0)

        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["Sample.iso"].waitForExistence(timeout: 8))
        rows["Sample.iso"].doubleClick()
        XCTAssertTrue(rows["Notes"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(window.descendants(matching: .any)["archiveAccess"].exists)
        XCTAssertTrue(window.staticTexts["只读"].exists)
        XCTAssertFalse(window.descendants(matching: .any)["archiveEdit"].exists)
        rows["Notes"].doubleClick()
        XCTAssertTrue(rows["Blue.txt"].waitForExistence(timeout: 5), app.debugDescription)
        rows["Blue.txt"].doubleClick()
        XCTAssertTrue(app.staticTexts["ISO Preview Blue.txt"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["cancelArchive"].click()
        XCTAssertTrue(window.sheets.firstMatch.waitForNonExistence(timeout: 3))
        rows["Blue.txt"].click()
        window.buttons["extractSelection"].click()
        let confirm = app.buttons["confirmArchive"]
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        confirm.click()
        let extracted = window.outlines["源面板文件列表"].outlineRows.containing(.staticText, identifier: "Blue.txt").firstMatch
        XCTAssertTrue(extracted.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(try String(contentsOf: fixture.directory.appending(path: "Blue.txt"), encoding: .utf8), "ISO Preview Blue.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appending(path: "Amber.txt").path))
    }
}
