import XCTest

@MainActor
final class BinaryPreviewUITests: XCTestCase {
    func testGallerySearchExtractPageAndEmptyFile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Sample.bin")
        let bytes = Data("Folio".utf8) + Data(repeating: 0, count: 65529) + Data("Folio".utf8)
        try bytes.write(to: file)
        try Data().write(to: fixture.directory.appending(path: "Empty.bin"))
        let source = Data(repeating: 0, count: 65536) + Data("lio".utf8)
        try source.write(to: fixture.directory.appending(path: "Source.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let item = window.outlineRows.staticTexts["Sample.bin"]
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        item.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()

        let search = window.textFields["binarySearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertFalse(window.buttons["binaryPrevious"].isEnabled)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        XCTAssertTrue(window.descendants(matching: .any)["previewOpen"].firstMatch.exists)
        XCTAssertFalse(window.buttons["editText"].exists)
        let first = window.staticTexts["binaryRow.0"]
        let rows = window.scrollViews.containing(.staticText, identifier: "binaryRow.0").firstMatch
        let top = first.frame.minY
        rows.scroll(byDeltaX: 0, deltaY: -1200)
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: false, timeout: 5))
        captureWindow(window, named: "T237 向下滚动十六进制页")
        XCTAssertLessThan(first.frame.minY, top - 50, first.debugDescription)
        search.click()
        search.typeText("Folio")
        window.buttons["binaryFind"].click()
        XCTAssertTrue(window.staticTexts["binaryOffset"].waitForExistence(timeout: 5))
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(rows.frame.contains(first.frame), first.debugDescription)
        captureWindow(window, named: "T237 回到页首第一个字节")
        let offset = window.staticTexts["binaryOffset"]
        XCTAssertEqual(offset.value as? String, "0x00000000")
        window.buttons["binaryFind"].click()
        let last = window.staticTexts["binaryRow.65528"]
        XCTAssertTrue(last.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertEqual(offset.value as? String, "0x0000FFFE")
        XCTAssertTrue(last.isHittable, last.debugDescription)
        XCTAssertTrue((last.value as? String)?.hasSuffix("46 6F  ......Fo") == true)
        captureWindow(window, named: "T237 跨块查找并定位到 0xFFFE")
        let next = window.buttons["binaryNext"]
        next.click()
        let tail = window.staticTexts["binaryRow.65536"]
        XCTAssertTrue(tail.waitForExistence(timeout: 5))
        XCTAssertTrue((tail.value as? String)?.hasSuffix("lio") == true)
        XCTAssertFalse(next.isEnabled)
        captureWindow(window, named: "T237 末页三个字节")
        window.buttons["binaryStrings"].click()
        let locate = app.links["binaryLocate.65534"]
        XCTAssertTrue(locate.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "value == %@", "Folio")).count, 2)
        captureWindow(window, named: "T237 提取连续字符串")
        locate.click()
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertTrue(offset.waitForExistence(timeout: 5))
        XCTAssertEqual(offset.value as? String, "0x0000FFFE")
        XCTAssertTrue(last.isHittable)
        window.buttons["binaryPrevious"].click()
        XCTAssertTrue(window.staticTexts["binaryRow.63488"].waitForExistence(timeout: 5))
        window.buttons["gridItem.Empty.bin"].click()
        XCTAssertTrue(window.staticTexts["binaryEmpty"].waitForExistence(timeout: 6))
        XCTAssertFalse(search.exists)
        captureWindow(window, named: "T237 空文件")
        window.buttons["gridItem.Source.txt"].click()
        let toggle = window.buttons["sourceBinary"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText("lio")
        window.buttons["binaryFind"].click()
        XCTAssertTrue(tail.waitForExistence(timeout: 5))
        XCTAssertEqual(offset.value as? String, "0x00010000")
        captureWindow(window, named: "T237 从源码查看文本预览范围外的三个字节")
        window.buttons["binaryFind"].click()
        XCTAssertTrue(window.staticTexts["binaryMissing"].waitForExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
