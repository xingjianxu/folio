import SQLite3
import XCTest

final class PaneTransferUITests: XCTestCase {
    @MainActor
    func testStatusControlsConfirmLockedTargetAndSwapWithoutWriting() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Output")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("One".utf8).write(to: fixture.directory.appending(path: "One.txt"))
        try fixture.start()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-FolioTestWindowSizes"]
        app.launchEnvironment["FOLIO_TEST_DATA_DIR"] = fixture.data.path
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let output = window.outlineRows.staticTexts["Output"]
        XCTAssertTrue(output.waitForExistence(timeout: 7))
        output.doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        let lock = window.buttons["statusTargetLock"]
        let swap = window.buttons["statusSwap"]
        let copy = window.buttons["statusCopy"]
        XCTAssertFalse(lock.exists)
        window.buttons["toggleSplitPane"].click()
        let item = window.outlineRows.staticTexts["One.txt"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        XCTAssertFalse(copy.isEnabled)
        item.click()
        XCTAssertTrue(lock.isHittable)
        lock.click()
        let target = window.staticTexts["paneTarget"]
        XCTAssertTrue((target.value as? String)?.contains("Output（已锁定）") == true)
        XCTAssertTrue(copy.isHittable)
        copy.click()
        let confirm = app.buttons["confirmTransfer"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, folder.path)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        swap.click()
        XCTAssertTrue((target.value as? String)?.hasSuffix("（已锁定）") == true)
        XCTAssertFalse((target.value as? String)?.contains("Output") == true)
        XCTAssertFalse(copy.isEnabled)
        lock.click()
        XCTAssertFalse((target.value as? String)?.contains("已锁定") == true)
        XCTAssertTrue(try files.contentsOfDirectory(atPath: folder.path).isEmpty)
        XCTAssertEqual(try jobCount(in: fixture), 0)
    }

    @MainActor
    func testNarrowSplitCopiesTwoItemsAndRejectsReplacedTarget() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Output")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let names = ["One.txt", "Two.txt"]
        for name in names { try Data(name.utf8).write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-FolioTestWindowSizes"]
        app.launchEnvironment["FOLIO_TEST_DATA_DIR"] = fixture.data.path
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        defer {
            if app.sheets.firstMatch.exists { app.typeKey(.escape, modifierFlags: []) }
            resizeWindow(window, toWidth: 720)
        }
        let output = window.outlineRows.staticTexts["Output"]
        XCTAssertTrue(output.waitForExistence(timeout: 7))
        output.doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(output.waitForExistence(timeout: 5))
        window.outlineRows.staticTexts[names[0]].click()
        XCUIElement.perform(withKeyModifiers: .command) {
            window.outlineRows.staticTexts[names[1]].click()
        }
        resizeWindow(window, toWidth: 520)
        let menu = window.descendants(matching: .any)["paneDirection"]
        XCTAssertTrue(window.buttons["focusedPaneTarget"].waitForExistence(timeout: 5))
        menu.click()
        captureWindow(window, named: "T071 窄窗双栏菜单")
        window.menuItems["复制到目标…"].click()
        let confirm = app.buttons["confirmTransfer"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        let title = app.descendants(matching: .any)["transferTitle"]
        XCTAssertTrue(title.label.contains("2") || (title.value as? String)?.contains("2") == true,
                      app.debugDescription)
        XCTAssertEqual(app.staticTexts["transferOrigin"].value as? String, fixture.directory.path)
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, folder.path)
        captureWindow(window, named: "T071 双栏复制确认")
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 6), app.debugDescription)
        for name in names {
            let copy = folder.appending(path: name)
            expectation(for: NSPredicate { _, _ in files.fileExists(atPath: copy.path) }, evaluatedWith: app)
            waitForExpectations(timeout: 7)
            XCTAssertEqual(try Data(contentsOf: copy), Data(name.utf8))
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(name.utf8))
        }

        let acceptedJobs = try jobCount(in: fixture)
        XCTAssertEqual(acceptedJobs, 1)
        menu.click()
        window.menuItems["移动到目标…"].click()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        let previous = fixture.directory.appending(path: "Previous")
        try files.moveItem(at: folder, to: previous)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertTrue(window.outlineRows.staticTexts["Previous"].waitForExistence(timeout: 6), app.debugDescription)
        let message = app.descendants(matching: .any)["transferMessage"]
        if !message.exists {
            app.typeKey(.return, modifierFlags: [])
        }
        XCTAssertTrue(message.waitForExistence(timeout: 7), app.debugDescription)
        let explanation = ([message] + message.staticTexts.allElementsBoundByIndex)
            .flatMap { [$0.label, $0.value as? String ?? ""] }.joined(separator: " ")
        XCTAssertTrue(explanation.contains("目标") && explanation.contains("重新选择"), explanation)
        XCTAssertFalse(confirm.isEnabled)
        captureWindow(window, named: "T071 目标已被替换")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(try files.contentsOfDirectory(atPath: folder.path).isEmpty)
        XCTAssertEqual(try jobCount(in: fixture), acceptedJobs)
        for name in names {
            let expected = Data(name.utf8)
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), expected)
            XCTAssertEqual(try Data(contentsOf: previous.appending(path: name)), expected)
        }
    }

    @MainActor
    private func jobCount(in fixture: LiveBrowserFixture) throws -> Int {
        let path = fixture.data.appending(path: "operations.sqlite3").path
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_busy_timeout(db, 5_000) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT count(*) FROM jobs", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { throw CocoaError(.fileReadUnknown) }
        return Int(sqlite3_column_int64(statement, 0))
    }

    @MainActor
    func testSingleMoveChoosesFolderAndCancelDoesNotWrite() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Output")
        let file = fixture.directory.appending(path: "Input.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("content".utf8).write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let menu = window.descendants(matching: .any)["paneDirection"]
        let row = window.outlineRows.staticTexts["Input.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 7))
        menu.click()
        XCTAssertFalse(window.menuItems["移动到…"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        row.click()
        let confirm = app.buttons["confirmTransfer"]
        for cancel in [true, false] {
            menu.click()
            window.menuItems["移动到…"].click()
            let button = app.buttons["Output"]
            XCTAssertTrue(button.waitForExistence(timeout: 7), app.debugDescription)
            XCTAssertFalse(confirm.isEnabled)
            captureWindow(window, named: "T071 单栏目标选择")
            button.click()
            XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, folder.path)
            captureWindow(window, named: "T071 移动前复核路径")
            if cancel {
                app.typeKey(.escape, modifierFlags: [])
                XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
                XCTAssertTrue(row.exists)
                XCTAssertEqual(try Data(contentsOf: file), Data("content".utf8))
            } else {
                confirm.click()
                XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), app.debugDescription)
            }
        }
        XCTAssertTrue(row.waitForNonExistence(timeout: 7))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Input.txt")), Data("content".utf8))
        captureWindow(window, named: "T071 移动完成后源列表刷新")
    }

    @MainActor
    func testFailedPickerNavigationClearsTargetAndAllowsValidParent() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Output")
        let child = folder.appending(path: "Later")
        let file = fixture.directory.appending(path: "Input.txt")
        let files = FileManager.default
        try files.createDirectory(at: child, withIntermediateDirectories: true)
        try Data("content".utf8).write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Input.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 7))
        row.click()
        window.descendants(matching: .any)["paneDirection"].click()
        window.menuItems["复制到…"].click()
        let confirm = app.buttons["confirmTransfer"]
        let output = app.buttons["Output"]
        XCTAssertTrue(output.waitForExistence(timeout: 7))
        output.click()
        let later = app.buttons["Later"]
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        XCTAssertTrue(confirm.isEnabled)
        try files.removeItem(at: child)
        later.click()
        XCTAssertTrue(app.buttons["重新加载"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(confirm.isEnabled)
        captureWindow(window, named: "T071 选取已失效的子目录")
        app.buttons["transferParent"].click()
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertTrue(try files.contentsOfDirectory(atPath: folder.path).isEmpty)
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), app.debugDescription)
        let copy = folder.appending(path: "Input.txt")
        expectation(for: NSPredicate { _, _ in files.fileExists(atPath: copy.path) }, evaluatedWith: app)
        waitForExpectations(timeout: 7)
        XCTAssertEqual(try Data(contentsOf: copy), Data("content".utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data("content".utf8))
    }
}
