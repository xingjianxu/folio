import AppKit
import XCTest

@MainActor
final class FileDragUITests: XCTestCase {
    private let files = FileManager.default

    private func drag(_ source: XCUIElement, to target: XCUIElement) {
        let center = CGVector(dx: 0.5, dy: 0.5)
        source.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.2, thenDragTo: target.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.7
        )
    }

    // Capture the real drag while XCTest is holding the pointer above the
    // destination. The two windows are positioned for the Tart 1440 pt screen.
    private func capturePreview(_ name: String, after delay: TimeInterval) -> Timer {
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated {
                let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                attachment.name = name
                attachment.lifetime = .keepAlways
                XCTContext.runActivity(named: "检查预览") { $0.add(attachment) }
            }
        }
    }

    func testSmallPointerMotionSelectsRowAndPreservesNativeMultiSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let names = ["A.txt", "B.txt", "C.txt", "D.txt"]
        for name in names { try Data().write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let rows = app.windows.firstMatch.outlineRows
        let files = names.map { rows.staticTexts[$0] }
        XCTAssertTrue(files[0].waitForExistence(timeout: 8))
        func selection() -> [Int] {
            names.indices.filter { rows.containing(.staticText, identifier: names[$0]).firstMatch.isSelected }
        }
        files[0].click()
        let point = files[1].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        point.click(forDuration: 0.2, thenDragTo: point.withOffset(CGVector(dx: 5, dy: 0)))
        XCTAssertEqual(selection(), [1])
        XCUIElement.perform(withKeyModifiers: .shift) { files[3].click() }
        XCTAssertEqual(selection(), [1, 2, 3])
        XCUIElement.perform(withKeyModifiers: .command) { files[2].click() }
        XCTAssertEqual(selection(), [1, 3])
        files[1].click()
        XCTAssertEqual(selection(), [1])

        let last = files[3].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let blank = last.withOffset(CGVector(dx: 0, dy: 60))
        blank.click(forDuration: 0.2, thenDragTo: files[2].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertEqual(selection(), [2, 3])
    }

    func testCommandDragMovesDirectoryWithoutOpeningTab() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Source", "Target"] {
            try files.createDirectory(at: fixture.directory.appending(path: name), withIntermediateDirectories: false)
        }
        try Data().write(to: fixture.directory.appending(path: "Source/Inside.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let rows = app.windows.firstMatch.outlineRows.staticTexts
        let source = rows["Source"]
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        XCUIElement.perform(withKeyModifiers: .command) {
            drag(source, to: rows["Target"])
        }
        XCTAssertTrue(source.waitForNonExistence(timeout: 6))
        XCTAssertTrue(rows["Target"].exists)
        XCTAssertFalse(rows["Inside.txt"].exists)
        XCTAssertTrue(files.fileExists(atPath: fixture.directory.appending(path: "Target/Source/Inside.txt").path))
    }

    func testSelectedRowsCopyToFolderWithOption() throws {
        try copyPairToFolder(usingChecks: false)
    }

    func testDraggingCheckedRowCopiesAllCheckedFiles() throws {
        try copyPairToFolder(usingChecks: true)
    }

    private func copyPairToFolder(usingChecks: Bool) throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Artwork")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let names = ["One.txt", "Two.txt"]
        for name in names { try Data(name.utf8).write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows[names[0]].waitForExistence(timeout: 7))
        if usingChecks {
            window.buttons["checkboxSelection"].click()
            for name in names { window.outlineRows.checkBoxes["checkItem." + name].click() }
        } else {
            rows[names[0]].click()
            XCUIElement.perform(withKeyModifiers: .command) { rows[names[1]].click() }
        }
        XCUIElement.perform(withKeyModifiers: .option) {
            drag(rows[names[1]], to: rows["Artwork"])
        }
        window.buttons["jobStatus"].click()
        XCTAssertTrue(app.popovers.staticTexts["复制"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.popovers.staticTexts["已完成"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(app.popovers.firstMatch, named: "T094 多选复制到文件夹")
        for name in names {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(name.utf8))
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: name)), Data(name.utf8))
        }
    }

    func testRoundTripWithFinder() throws {
        try roundTripWithFinder(usingChecks: false)
    }

    func testDragCheckedFilesToFinder() throws {
        try roundTripWithFinder(usingChecks: true)
    }

    private func roundTripWithFinder(usingChecks: Bool) throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let exchange = fixture.root.appending(path: "Folio-\(UUID().uuidString.prefix(8))")
        let folder = fixture.directory.appending(path: "Imports")
        for url in [exchange, folder] { try files.createDirectory(at: url, withIntermediateDirectories: false) }
        let incoming = exchange.appending(path: "FromFinder.txt")
        let outgoing = fixture.directory.appending(path: "FromFolio.txt")
        let second = fixture.directory.appending(path: "Checked.txt")
        let bytes = Data("fixture bytes".utf8)
        if usingChecks { try bytes.write(to: second) }
        for file in [incoming, outgoing] { try bytes.write(to: file) }
        try fixture.start()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-FolioTestWindowSizes"]
        app.launchEnvironment["FOLIO_TEST_DATA_DIR"] = fixture.data.path
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let imports = rows["Imports"]
        XCTAssertTrue(imports.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 520)
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        defer { app.activate(); resizeWindow(window, toWidth: 720) }

        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        NSWorkspace.shared.activateFileViewerSelecting([incoming])
        let panel = finder.windows[exchange.lastPathComponent]
        guard panel.waitForExistence(timeout: 6) else { return XCTFail("访达未显示临时目录") }
        defer {
            if panel.exists { panel.buttons[XCUIIdentifierCloseWindow].click() }
        }
        finder.typeKey("2", modifierFlags: .command)
        let corner = panel.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 96, dy: 6))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(
            CGVector(dx: 520 - panel.frame.minX, dy: 130 - panel.frame.minY)
        ))
        let input = panel.textFields.matching(NSPredicate(format: "value BEGINSWITH 'FromFinder'")).firstMatch
        captureWindow(panel, named: "T094 Finder 临时目录")
        guard input.waitForExistence(timeout: 5) else { return XCTFail(panel.debugDescription) }
        guard input.frame.minX > window.frame.maxX else { return XCTFail("访达窗口未与 Folio 并排") }
        let preview = capturePreview("T094 Finder 拖入预览", after: 3.8)
        drag(input, to: imports)
        preview.invalidate()
        app.activate()
        window.buttons["jobStatus"].click()
        let jobs = app.popovers.firstMatch
        guard jobs.staticTexts["已完成"].waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        captureWindow(jobs, named: "T094 Finder 拖入")
        let imported = folder.appending(path: incoming.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: imported), bytes)
        XCTAssertTrue(jobs.staticTexts["移动"].exists)
        XCTAssertFalse(files.fileExists(atPath: incoming.path))
        app.typeKey(.escape, modifierFlags: [])

        if usingChecks {
            window.buttons["checkboxSelection"].click()
            for file in [outgoing, second] {
                window.outlineRows.checkBoxes["checkItem." + file.lastPathComponent].click()
            }
        }
        let output = rows[outgoing.lastPathComponent]
        let outbound = capturePreview("T094 拖出至 Finder 预览", after: 4.9)
        let blank = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        XCUIElement.perform(withKeyModifiers: .option) {
            output.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click(
                forDuration: 0.2, thenDragTo: blank, withVelocity: .slow, thenHoldForDuration: 1.6
            )
        }
        outbound.invalidate()
        let result = panel.textFields.matching(NSPredicate(format: "value BEGINSWITH 'FromFolio'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5), panel.debugDescription)
        captureWindow(panel, named: "T094 拖出至 Finder")
        XCTAssertEqual(try Data(contentsOf: exchange.appending(path: outgoing.lastPathComponent)), bytes)
        XCTAssertEqual(try Data(contentsOf: outgoing), bytes)
        if usingChecks {
            XCTAssertEqual(try Data(contentsOf: exchange.appending(path: second.lastPathComponent)), bytes)
            XCTAssertEqual(try Data(contentsOf: second), bytes)
        }
    }

    func testCancelAndReadOnlyFolderCreateNoJobs() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let writable = fixture.directory.appending(path: "Writable")
        let locked = fixture.directory.appending(path: "Locked")
        let source = fixture.directory.appending(path: "Draft.txt")
        let data = Data("Original".utf8)
        try data.write(to: source)
        for url in [writable, locked] { try files.createDirectory(at: url, withIntermediateDirectories: false) }
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let input = rows[source.lastPathComponent]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        drag(input, to: rows["Locked"])
        XCUIElement.perform(withKeyModifiers: [.command, .option]) {
            drag(input, to: rows["Writable"])
        }
        guard app.menuItems["移动到这里"].waitForExistence(timeout: 4) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(app.menuItems["复制到这里"].exists)
        captureWindow(window, named: "T094 拖放操作菜单")
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["jobStatus"].click()
        XCTAssertTrue(app.staticTexts["暂无后台任务"].waitForExistence(timeout: 4))
        captureWindow(app.popovers.firstMatch, named: "T094 只读目录及取消均未提交")
        XCTAssertEqual(try Data(contentsOf: source), data)
        for url in [writable, locked] {
            XCTAssertTrue(try files.contentsOfDirectory(atPath: url.path).isEmpty)
        }
    }

    func testDeletingDestinationWhileChoosingActionPreventsSubmission() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let target = fixture.directory.appending(path: "Output")
        let source = fixture.directory.appending(path: "Draft.txt")
        let content = Data("Keep the original".utf8)
        try content.write(to: source)
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let input = rows[source.lastPathComponent]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCUIElement.perform(withKeyModifiers: [.command, .option]) {
            drag(input, to: rows[target.lastPathComponent])
        }
        let move = app.menuItems["移动到这里"]
        XCTAssertTrue(move.waitForExistence(timeout: 4))
        // The target was writable during the preview, and disappears before approval.
        try files.removeItem(at: target)
        move.click()
        XCTAssertTrue(app.staticTexts["无法完成拖放"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "T109 选择移动时目标已删除")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(rows[target.lastPathComponent].waitForNonExistence(timeout: 5))
        window.buttons["jobStatus"].click()
        XCTAssertTrue(app.popovers.staticTexts["暂无后台任务"].waitForExistence(timeout: 5))
        captureWindow(app.popovers.firstMatch, named: "T109 目标丢失未提交任务")
        XCTAssertEqual(try Data(contentsOf: source), content)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: fixture.directory.path), [source.lastPathComponent])
    }

    func testMoveAcrossPanesIntoEmptyFolder() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Empty")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let input = fixture.directory.appending(path: "Draft.txt")
        let content = Data("Move across panes".utf8)
        try content.write(to: input)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Empty"]
        let blank = window.staticTexts["此文件夹为空"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.doubleClick()
        XCTAssertTrue(blank.waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        let draft = window.outlineRows.staticTexts["Draft.txt"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let previous = draft.frame
        drag(draft, to: blank)
        XCTAssertTrue(blank.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(draft.waitForExistence(timeout: 6))
        XCTAssertLessThan(draft.frame.midX, previous.midX)
        captureWindow(window, named: "T094 拖入另一栏的空目录")
        XCTAssertFalse(files.fileExists(atPath: input.path))
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: input.lastPathComponent)), content)
    }
}
