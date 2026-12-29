import XCTest

final class AdvancedFilterUITests: XCTestCase {
    @MainActor
    func testCombinedOptionsAndCorrectionInLiveDirectory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try FileManager.default.createDirectory(at: fixture.directory.appending(path: "Album"),
                                                withIntermediateDirectories: false)
        for name in ["Notes.md", "photo1.jpg", "Photo2.jpg", "Photo3.png", ".Photo4.jpg"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let album = rows.staticTexts["Album"]
        let notes = rows.staticTexts["Notes.md"]
        let photo = rows.containing(.staticText, identifier: "Photo2.jpg").firstMatch
        let options = window.menuButtons["filterOptions"]
        func choose(_ label: String) {
            XCTAssertTrue(options.waitForExistence(timeout: 4), window.debugDescription)
            options.click()
            let item = app.menuItems[label]
            XCTAssertTrue(item.waitForExistence(timeout: 3), app.debugDescription)
            item.click()
        }

        XCTAssertTrue(notes.waitForExistence(timeout: 7))
        notes.click()
        app.typeText("Photo")
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        choose("区分大小写")
        XCTAssertTrue(rows.staticTexts["photo1.jpg"].waitForNonExistence(timeout: 5))
        choose("过滤文件夹")
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        choose("多关键词（空格分隔，全部匹配）")
        app.typeText(" jpg")
        XCTAssertTrue(rows.staticTexts["Photo3.png"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(photo.exists)
        XCTAssertEqual(rows.count, 2)
        captureWindow(window, named: "T107 多关键词区分大小写并保留文件夹")

        choose("正则表达式")
        app.typeText("[")
        let error = window.descendants(matching: .any)["filterError"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(photo.exists)
        XCTAssertTrue(album.exists)
        XCTAssertFalse(window.buttons["retryDirectoryLoad"].exists)
        captureWindow(window, named: "T107 表达式未完成时保留结果")
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(error.waitForNonExistence(timeout: 5))
        app.typeText("$")
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        window.buttons["toggleQuickFind"].click()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(photo.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertEqual(rows.count, 5)
        captureWindow(window, named: "T107 纠正正则并定位同一文件")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rows.containing(.staticText, identifier: "Notes.md").firstMatch
            .wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(options.exists)
        captureWindow(window, named: "T107 Esc 恢复原选区")
    }

    @MainActor
    func testWildcardAndEscapeAfterInvalidPatternRestoreScrolledAnchor() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for index in 1...60 {
            try Data().write(to: fixture.directory.appending(path: "File\(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["File1.txt"]
        let last = window.outlineRows.staticTexts["File60.txt"]
        XCTAssertTrue(first.waitForExistence(timeout: 7))
        first.click()
        app.typeKey(.end, modifierFlags: [])
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 4))
        last.click()
        let previous = last.frame.midY
        app.typeText("File")
        let options = window.menuButtons["filterOptions"]
        XCTAssertTrue(options.waitForExistence(timeout: 4))
        options.click()
        app.menuItems["通配符（* 和 ?）"].click()
        app.typeText("?.*")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(last.waitForNonExistence(timeout: 5))
        XCTAssertEqual(window.outlineRows.count, 9)
        captureWindow(window, named: "T107 单字符和任意长度通配符")
        options.click()
        app.menuItems["正则表达式"].click()
        app.typeText("[")
        XCTAssertTrue(window.descendants(matching: .any)["filterError"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "File60.txt").firstMatch.isSelected)
        XCTAssertEqual(last.frame.midY, previous, accuracy: 2)
        captureWindow(window, named: "T107 非法正则下 Esc 恢复滚动位置")
    }
}
