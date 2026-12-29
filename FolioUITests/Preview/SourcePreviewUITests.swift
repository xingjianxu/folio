import XCTest

@MainActor
final class SourcePreviewUITests: XCTestCase {
    func testGalleryFoldReinterpretAndInspectOriginalBytes() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Sample.swift")
        let invalid = fixture.directory.appending(path: "Broken.txt")
        let bytes = Data("""
        struct Sample {
            let title = "Café"
            func count() -> Int {
                // Keep this value
                return 42
            }
        }
        """.utf8)
        let binary = Data([0, 0xFA, 0xFE, 0xA1, 0x22, 0x45, 0x01, 0x20, 0xFF])
        try bytes.write(to: file)
        try binary.write(to: invalid)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 900)
        let item = window.outlineRows.staticTexts["Sample.swift"]
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        item.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()

        func shows(_ text: String) -> Bool {
            window.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
                .waitForExistence(timeout: 5)
        }
        func select(_ name: String) {
            window.descendants(matching: .any)["sourceEncoding"].firstMatch.click()
            app.menuItems[name].click()
        }
        XCTAssertTrue(shows("Café"), window.debugDescription)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        captureWindow(window, named: "T230 原始行号及源码高亮")
        let fold = window.buttons["sourceFold"]
        fold.click()
        XCTAssertTrue(shows("Sample {\n}"), window.debugDescription)
        captureWindow(window, named: "T230 折叠保留首末行号")
        fold.click()
        XCTAssertTrue(shows("return 42"))
        // In the native gutter, click the third logical line (8 pt inset plus 2.5 rows).
        let editor = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "struct Sample")).firstMatch
        editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -10, dy: 48)).click()
        XCTAssertTrue(shows("Int {\n    }"), window.debugDescription)
        XCTAssertTrue(shows("Café"))
        captureWindow(window, named: "T230 单独折叠内层函数")
        fold.click()
        XCTAssertTrue(shows("return 42"))
        select("ISO-8859-1")
        XCTAssertTrue(shows("CafÃ©"), window.debugDescription)
        select("UTF-8")
        XCTAssertTrue(shows("Café"))
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        window.buttons["gridItem.Broken.txt"].click()
        let error = window.staticTexts["sourceDecodeError"]
        XCTAssertTrue(error.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.buttons["Quick Look"].exists)
        captureWindow(window, named: "T230 无法解码时可切换编码或查看二进制")
        let toggle = window.buttons["sourceBinary"]
        toggle.click()
        let first = window.staticTexts["binaryRow.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue((first.value as? String)?.hasPrefix("00000000  00 FA FE A1 22 45 01 20") == true)
        XCTAssertTrue((window.staticTexts["binaryRow.8"].value as? String)?.hasPrefix("00000008  FF") == true)
        captureWindow(window, named: "T230 二进制字节和尾行")
        toggle.click()
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        window.buttons["Quick Look"].click()
        XCTAssertTrue(error.waitForNonExistence(timeout: 5))
        XCTAssertTrue(window.descendants(matching: .any)["previewOpen"].firstMatch.exists)
        XCTAssertEqual(try Data(contentsOf: invalid), binary)
    }
}
