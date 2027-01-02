import AppKit
import XCTest

@MainActor
final class FileClipboardUITests: XCTestCase {
    func testCopyThenMoveToCurrentDirectoryAndInspectJobs() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let original = fixture.directory.appending(path: "Draft.txt")
        let copy = fixture.directory.appending(path: "Copies")
        let moved = fixture.directory.appending(path: "Moved")
        let files = FileManager.default
        for folder in [copy, moved] { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
        let contents = Data("original".utf8)
        try contents.write(to: original)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let draft = window.outlineRows.staticTexts["Draft.txt"]
        XCTAssertTrue(draft.waitForExistence(timeout: 7))
        draft.click()
        app.typeKey("c", modifierFlags: .command)
        for folder in [copy, moved] {
            let row = window.outlineRows.staticTexts[folder.lastPathComponent]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.doubleClick()
            XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
            app.typeKey("v", modifierFlags: folder == copy ? .command : [.command, .option])
            XCTAssertTrue(draft.waitForExistence(timeout: 7), app.debugDescription)
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Draft.txt")), contents)
            XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
            if folder == copy {
                window.buttons["collapseJobs"].click()
                XCTAssertTrue(window.jobDock.waitForNonExistence(timeout: 5))
                XCTAssertEqual(try Data(contentsOf: original), contents)
                app.typeKey("[", modifierFlags: .command)
            }
        }
        XCTAssertFalse(files.fileExists(atPath: original.path))
        window.showJobHistory()
        let panel = window.jobDock
        XCTAssertTrue(panel.staticTexts["移动"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(panel.staticTexts["复制"].exists)
        XCTAssertEqual(panel.staticTexts.matching(NSPredicate(format: "value == '已完成'")).count, 2)
        captureWindow(panel, named: "T090 复制与移动任务")
    }

    func testExternalFileURLUsesExistingConflictDecision() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let source = fixture.root.appending(path: "作品 1.txt")
        let existing = fixture.directory.appending(path: source.lastPathComponent)
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: existing)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts[source.lastPathComponent].waitForExistence(timeout: 7))
        let board = NSPasteboard.general
        board.clearContents()
        XCTAssertTrue(board.writeObjects([source as NSURL]))
        app.menuBars.menuBarItems["Edit"].click()
        app.menuBars.menuItems["Paste"].click()
        let status = window.buttons["jobStatus"]
        XCTAssertTrue(status.wait(for: \.label, toEqual: "等待决定 1", timeout: 7), app.debugDescription)
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        let skip = app.buttons["skipConflict.0"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        captureWindow(window.jobDock, named: "T090 外部文件 URL 等待冲突决定")
        skip.click()
        XCTAssertTrue(skip.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: existing), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: source), Data("new".utf8))
    }

    func testStaleSourceAndPathEditorDoNotSubmit() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let original = fixture.directory.appending(path: "Draft.txt")
        let output = fixture.directory.appending(path: "Out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        try Data("old".utf8).write(to: original)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let draft = window.outlineRows.staticTexts["Draft.txt"]
        XCTAssertTrue(draft.waitForExistence(timeout: 7))
        draft.click()
        app.typeKey("c", modifierFlags: .command)
        window.outlineRows.staticTexts["Out"].doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        try Data("new".utf8).write(to: original, options: .atomic)
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["来源项目已更改，请重新复制。"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "T090 拒绝同路径替换")
        app.typeKey(.return, modifierFlags: [])
        window.buttons["editPath"].click()
        let editor = window.textFields["pathEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("draft")
        app.typeKey(.leftArrow, modifierFlags: [.command, .shift])
        app.typeKey("c", modifierFlags: .command)
        app.typeText("text")
        app.typeKey("v", modifierFlags: .command)
        XCTAssertEqual(editor.value as? String, "textdraft")
        captureWindow(window, named: "T090 路径编辑器保留文本粘贴")
        window.buttons["cancelPath"].click()
        app.typeKey("v", modifierFlags: .command)
        window.buttons["jobStatus"].click()
        XCTAssertTrue(app.staticTexts["暂无后台任务"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: original), Data("new".utf8))
    }

    func testShiftPasteAndShiftMoveVerifyInSameJob() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let original = fixture.directory.appending(path: "Payload.bin")
        let copyDir = fixture.directory.appending(path: "CopyVerified")
        let moveDir = fixture.directory.appending(path: "MoveVerified")
        for folder in [copyDir, moveDir] {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let contents = Data((0..<(512 * 1024)).map { UInt8($0 & 0xFF) })
        try contents.write(to: original)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Payload.bin"]
        XCTAssertTrue(row.waitForExistence(timeout: 7))
        row.click()
        app.typeKey("c", modifierFlags: .command)

        // Shift+Cmd+V: paste and verify in the same copy job.
        let copyFolderRow = window.outlineRows.staticTexts["CopyVerified"]
        XCTAssertTrue(copyFolderRow.waitForExistence(timeout: 5))
        copyFolderRow.doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        app.typeKey("v", modifierFlags: [.command, .shift])
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: copyDir.appending(path: "Payload.bin")), contents)
        XCTAssertTrue(files.fileExists(atPath: original.path))
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        window.buttons["collapseJobs"].click()
        XCTAssertTrue(window.jobDock.waitForNonExistence(timeout: 5))

        // Option+Shift+Cmd+V: move and verify in the same move job.
        app.typeKey("[", modifierFlags: .command)
        let moveFolderRow = window.outlineRows.staticTexts["MoveVerified"]
        XCTAssertTrue(moveFolderRow.waitForExistence(timeout: 5))
        moveFolderRow.doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        app.typeKey("v", modifierFlags: [.command, .option, .shift])
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: moveDir.appending(path: "Payload.bin")), contents)
        XCTAssertFalse(files.fileExists(atPath: original.path))

        window.showJobHistory()
        let panel = window.jobDock
        XCTAssertTrue(panel.staticTexts["移动"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(panel.staticTexts["复制"].exists)
        XCTAssertEqual(panel.staticTexts.matching(NSPredicate(format: "value == '已完成'")).count, 2)
    }
}
