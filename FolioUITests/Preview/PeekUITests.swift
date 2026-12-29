import XCTest

@MainActor
final class PeekUITests: XCTestCase {
    func testEscapeRestoresScrolledParentAfterNestedVisit() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for index in 1...40 {
            let child = fixture.directory.appending(path: "Folder \(index)/Nested")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        }
        try Data().write(to: fixture.directory.appending(path: "Folder 40/Nested/Item.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let names = window.outlineRows.staticTexts
        XCTAssertTrue(names["Folder 1"].waitForExistence(timeout: 8))
        names["Folder 1"].click()
        app.typeKey(.end, modifierFlags: [])
        let last = names["Folder 40"]
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 4))
        last.click()
        let priorY = last.frame.midY
        captureWindow(window, named: "T222 展开前的父列表末尾")
        window.buttons["beginPeek"].click()
        XCTAssertTrue(names["Nested"].waitForExistence(timeout: 5))
        names["Nested"].doubleClick()
        XCTAssertTrue(names["Item.txt"].waitForExistence(timeout: 5))
        names["Item.txt"].click()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Folder 40").firstMatch.isSelected)
        XCTAssertEqual(last.frame.midY, priorY, accuracy: 2)
        captureWindow(window, named: "T222 Esc 恢复同一行同一位置")
    }

    func testNestedFolderDragCloseAndPromotePane() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let nested = fixture.directory.appending(path: "Album/Cover")
        let target = nested.appending(path: "Exports")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for name in ["One.txt", "Two.txt", "Other.txt"] {
            try Data(name.utf8).write(to: nested.appending(path: name))
        }
        try Data().write(to: fixture.directory.appending(path: "Sibling.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 900)
        let rows = window.outlineRows
        let names = rows.staticTexts
        let album = rows.containing(.staticText, identifier: "Album").firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8))
        album.click()
        window.buttons["beginPeek"].click()
        let cover = names["Cover"]
        XCTAssertTrue(cover.waitForExistence(timeout: 5), window.debugDescription)
        cover.doubleClick()
        XCTAssertTrue(names["One.txt"].waitForExistence(timeout: 5))
        names["One.txt"].click()
        XCUIElement.perform(withKeyModifiers: .command) { names["Two.txt"].click() }
        captureWindow(window, named: "T222 临时展开子目录并多选")
        let center = CGVector(dx: 0.5, dy: 0.5)
        XCUIElement.perform(withKeyModifiers: .option) {
            names["Two.txt"].coordinate(withNormalizedOffset: center).click(
                forDuration: 0.2, thenDragTo: names["Exports"].coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.7
            )
        }
        let copied = NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: target.appending(path: "Two.txt").path)
        }
        expectation(for: copied, evaluatedWith: nil)
        waitForExpectations(timeout: 6)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted(), ["One.txt", "Two.txt"])
        try Data().write(to: fixture.directory.appending(path: "Third.txt"))
        window.buttons["closePeek"].click()
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        XCTAssertTrue(names["Third.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(album.isSelected)
        captureWindow(window, named: "T222 退出恢复父选区和目录更新")
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(rows.containing(.staticText, identifier: "Sibling.txt").firstMatch.isSelected)
        album.click()
        window.buttons["beginPeek"].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 5))
        cover.click()
        window.buttons["peekToPane"].click()
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.containing(.staticText, identifier: "Cover").firstMatch.isSelected)
        XCTAssertFalse(window.buttons["closePeek"].exists)
        captureWindow(window, named: "T222 保留父列表并转为右侧面板")
    }

    func testFilePreviewFollowsSelectionAndPromotesToTab() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt"] {
            try Data("Preview \(name)".utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.containing(.staticText, identifier: "A.txt").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        window.buttons["beginPeek"].click()
        func text(_ suffix: String) -> XCUIElement {
            window.textViews.matching(NSPredicate(format: "value == %@", "Preview " + suffix)).firstMatch
        }
        XCTAssertTrue(text("A.txt").waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        window.buttons["gridItem.B.txt"].click()
        XCTAssertTrue(text("B.txt").waitForExistence(timeout: 6))
        captureWindow(window, named: "T222 在临时画廊中切换文件")
        window.buttons["peekToTab"].click()
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertEqual(tabs.count, 2)
        XCTAssertTrue(text("B.txt").waitForExistence(timeout: 5))
        XCTAssertFalse(window.buttons["closePeek"].exists)
        captureWindow(window, named: "T222 文件画廊转为位置标签")
        tabs.element(boundBy: 0).click()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.isSelected)
    }
}
