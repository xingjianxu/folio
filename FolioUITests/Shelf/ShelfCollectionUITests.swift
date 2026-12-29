import XCTest

@MainActor
final class ShelfCollectionUITests: XCTestCase {
    func testSaveManualOrderAndOpenFromClearedShelf() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let names = ["Alpha.txt", "Zulu.txt"]
        for name in names {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlines["源面板文件列表"].outlineRows.staticTexts
        for name in names.reversed() {
            let row = rows[name]
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            row.click()
            app.typeKey("s", modifierFlags: [.command, .shift])
        }

        let status = window.buttons["shelfStatus"]
        XCTAssertTrue(status.wait(for: \.label, toEqual: "暂存区，2 项", timeout: 5))
        status.click()
        let save = app.buttons["shelfSaveCollection"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), app.debugDescription)
        save.click()
        let field = app.textFields["shelfCollectionName"]
        let confirm = app.buttons["shelfConfirmCollection"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(field.value as? String, "暂存区")
        captureWindow(app.popovers.firstMatch, named: "T175 有序引用与集合名称")
        confirm.click()
        let open = app.buttons["shelfOpenCollection"]
        XCTAssertTrue(open.waitForExistence(timeout: 6), app.debugDescription)

        // Reopen the popover to verify the link survives presentation changes, then clear.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(open.waitForNonExistence(timeout: 5))
        status.click()
        let picker = app.descendants(matching: .any)["shelfPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems["清空引用…"].firstMatch.click()
        let clear = app.buttons["清空暂存区"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5), app.debugDescription)
        clear.click()
        XCTAssertTrue(status.wait(for: \.label, toEqual: "暂存区，0 项", timeout: 5))
        if !open.exists { status.click() }
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(app.popovers.firstMatch, named: "T175 清空暂存后仍能定位集合")
        open.click()
        let collection = window.buttons["collectionEditRule"]
        XCTAssertTrue(collection.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(rows["Zulu.txt"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(rows["Alpha.txt"].exists)
        XCTAssertLessThan(rows["Zulu.txt"].frame.midY, rows["Alpha.txt"].frame.midY)
        captureWindow(window, named: "T175 集合保留手动顺序与独立引用")
        for name in names {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(name.utf8))
        }
    }
}
