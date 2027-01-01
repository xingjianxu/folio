import XCTest

@MainActor
final class ShelfTransferUITests: XCTestCase {
    func testPopoverCopiesShelfToLockedTargetAndClearingDoesNotCancelConflict() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Output")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: folder.appending(path: "Brief.txt"))
        for name in ["Brief.txt", "Other.txt"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlines["源面板文件列表"].outlineRows.staticTexts
        XCTAssertTrue(rows["Output"].waitForExistence(timeout: 8))
        rows["Output"].doubleClick()
        XCTAssertTrue(rows["Brief.txt"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(rows["Other.txt"].waitForExistence(timeout: 5))
        window.descendants(matching: .any)["paneDirection"].click()
        window.menuItems["锁定目标"].click()
        rows["Brief.txt"].click()
        app.typeKey("s", modifierFlags: [.command, .shift])
        let status = window.buttons["shelfStatus"]
        XCTAssertTrue(status.wait(for: \.label, toEqual: "暂存区，1 项", timeout: 5))
        rows["Other.txt"].click()
        status.click()
        let copy = app.buttons["shelfCopy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        captureWindow(app.popovers.firstMatch, named: "暂存浮层中的来源和锁定目标")
        copy.click()
        let confirm = app.buttons["confirmTransfer"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue((app.staticTexts["transferOrigin"].value as? String)?.contains("暂存区") == true)
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, folder.path)
        XCTAssertTrue(app.sheets.staticTexts["Brief.txt"].exists)
        captureWindow(window, named: "浏览选中 Other，复制来源仍为暂存区 Brief")
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), app.debugDescription)
        let jobs = window.buttons["jobStatus"]
        XCTAssertTrue(jobs.wait(for: \.label, toEqual: "等待决定 1", timeout: 7))
        status.click()
        let picker = app.descendants(matching: .any)["shelfPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems["清空引用…"].firstMatch.click()
        let clear = app.buttons["清空暂存区"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5), app.debugDescription)
        clear.click()
        XCTAssertTrue(status.wait(for: \.label, toEqual: "暂存区，0 项", timeout: 5))
        if app.popovers.firstMatch.exists { app.typeKey(.escape, modifierFlags: []) }
        captureWindow(window, named: "已清空引用，任务仍等待决定")
        window.showJobHistory()
        let keep = app.buttons["keepBoth.0"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5), app.debugDescription)
        keep.click()
        XCTAssertTrue(window.jobDock.staticTexts["Brief 2.txt"].waitForExistence(timeout: 7))
        captureWindow(window.jobDock, named: "清空后保留双方并交付原任务")
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Brief 2.txt")), Data("Brief.txt".utf8))
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Brief.txt")), Data("original".utf8))
        XCTAssertFalse(files.fileExists(atPath: folder.appending(path: "Other.txt").path))
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Brief.txt")), Data("Brief.txt".utf8))
    }

    func testDockedShelfRejectsReplacedSourceOnMove() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Output")
        let file = fixture.directory.appending(path: "Source.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Source.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        app.typeKey("s", modifierFlags: [.command, .shift])
        window.descendants(matching: .any)["paneDirection"].click()
        window.menuItems["新建暂存面板"].click()
        let move = window.buttons["shelfMove"]
        XCTAssertTrue(move.waitForExistence(timeout: 6))
        captureWindow(window, named: "常驻暂存面板中的复制和移动")
        move.click()
        let output = app.sheets.buttons["Output"]
        XCTAssertTrue(output.waitForExistence(timeout: 6), app.debugDescription)
        output.click()
        let destination = app.staticTexts["transferDestination"]
        expectation(for: NSPredicate(format: "value == %@", folder.path), evaluatedWith: destination)
        waitForExpectations(timeout: 5)
        let confirm = app.buttons["confirmTransfer"]
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        try FileManager.default.moveItem(at: file, to: fixture.root.appending(path: "moved"))
        try Data("replacement".utf8).write(to: file)
        confirm.click()
        XCTAssertTrue(app.descendants(matching: .any)["transferMessage"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(confirm.isEnabled)
        captureWindow(window, named: "暂存来源同名替换后拒绝移动")
        XCTAssertEqual(try Data(contentsOf: file), Data("replacement".utf8))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
