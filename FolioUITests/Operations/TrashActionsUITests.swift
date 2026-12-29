import XCTest

@MainActor
final class TrashActionsUITests: XCTestCase {
    func testRestoreToOriginalDefersConflictAndRestoresOtherItem() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let a = fixture.directory.appending(path: "A.txt")
        let b = fixture.directory.appending(path: "B.txt")
        try Data("first".utf8).write(to: a)
        try Data("second".utf8).write(to: b)
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["A.txt"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        XCUIElement.perform(withKeyModifiers: .command) { window.outlineRows.staticTexts["B.txt"].click() }
        app.typeKey(.delete, modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["移入废纸篓 · 2 项，可恢复"].waitForExistence(timeout: 5))
        let confirm = app.buttons["confirmDelete"]
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: fixture.data.appending(path: "Studio/A.txt")), Data("first".utf8))
        try Data("existing".utf8).write(to: a)
        window.buttons["sidebar.trash"].click()
        let sheet = window.sheets.firstMatch
        let trashA = sheet.staticTexts["A.txt"]
        XCTAssertTrue(trashA.waitForExistence(timeout: 5), app.debugDescription)
        trashA.click()
        XCUIElement.perform(withKeyModifiers: .command) { sheet.staticTexts["B.txt"].click() }
        captureWindow(window, named: "T105 多选原位还原")
        app.buttons["trash.restore"].click()
        let keep = app.buttons["trash.keepBoth"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: b), Data("second".utf8))
        XCTAssertEqual(try Data(contentsOf: a), Data("existing".utf8))
        captureWindow(window, named: "T105 仅冲突项等待决策")
        keep.click()
        XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
        XCTAssertTrue(trashA.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: a), Data("existing".utf8))
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "A 2.txt")), Data("first".utf8))
        app.buttons["trash.close"].click()
        XCTAssertTrue(window.outlineRows.staticTexts["A 2.txt"].waitForExistence(timeout: 5))
    }

    func testChooseFolderCancelEmptyAndRejectRevokedPermission() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let folder = fixture.directory.appending(path: "Output")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try fixture.start(withTrashFixture: true)
        let studio = fixture.data.appending(path: "Studio")
        let archive = fixture.data.appending(path: "Archive")
        let archived = archive.appending(path: "Save.txt")
        for name in ["Left.txt", "Right.txt"] {
            try Data(name.utf8).write(to: studio.appending(path: name))
        }
        try Data("safe".utf8).write(to: archived)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Output"].waitForExistence(timeout: 8))
        window.buttons["sidebar.trash"].click()
        let left = app.staticTexts["Left.txt"]
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        left.click()
        XCUIElement.perform(withKeyModifiers: .command) { app.staticTexts["Right.txt"].click() }
        XCTAssertFalse(app.buttons["trash.restore"].isEnabled)
        app.buttons["trash.choose"].click()
        XCTAssertTrue(app.buttons["Output"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Output"].click()
        let restore = app.buttons["trash.confirmRestore"]
        XCTAssertTrue(restore.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        captureWindow(window, named: "T105 指定还原文件夹")
        restore.click()
        XCTAssertTrue(left.waitForNonExistence(timeout: 5), app.debugDescription)
        for name in ["Left.txt", "Right.txt"] {
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: name)), Data(name.utf8))
        }
        try Data("untouched".utf8).write(to: studio.appending(path: "Other.txt"))
        app.buttons["trash.refresh"].click()
        XCTAssertTrue(app.staticTexts["Other.txt"].waitForExistence(timeout: 5))
        app.popUpButtons["trash.device"].click()
        app.menuItems["Archive"].click()
        let empty = app.buttons["trash.empty"]
        empty.click()
        let remove = app.buttons["永久删除"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "T105 单独确认清空 Archive")
        app.buttons["取消"].click()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: archived), Data("safe".utf8))
        empty.click()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: archive.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: archive.path) }
        remove.click()
        XCTAssertTrue(app.descendants(matching: .any)["trash.failure"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Save.txt"].exists)
        XCTAssertEqual(try Data(contentsOf: archived), Data("safe".utf8))
        captureWindow(window, named: "T105 撤销权限保留回收项")
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: archive.path)
        empty.click()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.click()
        XCTAssertTrue(app.staticTexts["废纸篓为空"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(files.fileExists(atPath: archived.path))
        XCTAssertEqual(try Data(contentsOf: studio.appending(path: "Other.txt")), Data("untouched".utf8))
        captureWindow(window, named: "T105 按设备清空完成")
    }
}
