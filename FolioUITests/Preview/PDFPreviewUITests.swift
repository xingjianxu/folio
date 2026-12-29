import PDFKit
import XCTest

@MainActor
final class PDFPreviewUITests: XCTestCase {
    private func makeDocuments(in directory: URL) throws -> Data {
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: nil, nil))
        for title in ["Forest trails", "Lake trail", "Forest map"] {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 48)])
            context.textPosition = CGPoint(x: 60, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
        try (data as Data).write(to: directory.appending(path: "Plain.pdf"))
        // Re-encoding an unmodified page tree can discard the new outline.
        let pages = try XCTUnwrap(PDFDocument(data: data as Data))
        let document = PDFDocument()
        for index in 0..<pages.pageCount {
            document.insert(try XCTUnwrap(pages.page(at: index)), at: index)
        }
        let root = PDFOutline()
        let chapter = PDFOutline()
        chapter.label = "Trails"
        chapter.destination = PDFDestination(page: try XCTUnwrap(document.page(at: 0)), at: CGPoint(x: 0, y: 792))
        root.insertChild(chapter, at: 0)
        let map = PDFOutline()
        map.label = "Map"
        map.destination = PDFDestination(page: try XCTUnwrap(document.page(at: 2)), at: CGPoint(x: 0, y: 792))
        chapter.insertChild(map, at: 0)
        document.outlineRoot = root
        let original = try XCTUnwrap(document.dataRepresentation())
        let saved = try XCTUnwrap(PDFDocument(data: original))
        XCTAssertEqual(saved.outlineRoot?.child(at: 0)?.child(at: 0)?.label, "Map")
        try original.write(to: directory.appending(path: "Guide.PDF"))
        let locked = try XCTUnwrap(document.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "owner", PDFDocumentWriteOption.userPasswordOption: "reader"
        ]))
        try locked.write(to: directory.appending(path: "Locked.pdf"))
        try Data("Broken".utf8).write(to: directory.appending(path: "Broken.pdf"))
        return original
    }

    func testReadOnlyNavigationSearchAndFailures() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let original = try makeDocuments(in: fixture.directory)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let item = window.outlineRows.staticTexts["Guide.PDF"]
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        item.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        func check(_ id: String, _ text: String) {
            let field = window.staticTexts[id]
            if field.exists, field.value as? String == text { return }
            XCTAssertTrue(field.waitForExistence(timeout: 5), window.debugDescription)
            expectation(for: NSPredicate(format: "value == %@", text), evaluatedWith: field)
            waitForExpectations(timeout: 4)
        }

        check("pdfPage", "1 / 3")
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        XCTAssertFalse(window.buttons["pdfPrevious"].isEnabled)
        window.buttons["pdfThumbnails"].click()
        let strip = window.descendants(matching: .any)["pdfPageStrip"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 4), window.debugDescription)
        // The native thumbnail strip doesn't provide a stable identifier per page.
        strip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).click()
        check("pdfPage", "2 / 3")
        window.buttons["pdfOutline"].click()
        let section = app.buttons["pdfSection.Map"]
        XCTAssertTrue(section.waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "T228 嵌套大纲")
        section.click()
        check("pdfPage", "3 / 3")
        XCTAssertFalse(window.buttons["pdfNext"].isEnabled)
        captureWindow(window, named: "T228 大纲跳到第三页和页缩略图")
        window.buttons["pdfPrevious"].click()
        check("pdfPage", "2 / 3")
        window.buttons["pdfSearch"].click()
        let field = window.textFields["pdfQuery"]
        field.click()
        field.typeText("forest")
        window.buttons["pdfNextMatch"].click()
        check("pdfMatch", "1 / 2")
        check("pdfPage", "1 / 3")
        window.buttons["pdfNextMatch"].click()
        check("pdfMatch", "2 / 2")
        check("pdfPage", "3 / 3")
        captureWindow(window, named: "T228 第三页中的第二个匹配")
        window.buttons["pdfPreviousMatch"].click()
        check("pdfPage", "1 / 3")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("missing")
        window.buttons["pdfNextMatch"].click()
        XCTAssertTrue(window.staticTexts["pdfNoMatch"].waitForExistence(timeout: 4))
        XCTAssertFalse(window.staticTexts["pdfMatch"].exists)
        let pages = window.scrollViews.containing(.staticText, identifier: "Forest trails").firstMatch
        pages.scroll(byDeltaX: 0, deltaY: -3600)
        check("pdfPage", "3 / 3")
        window.buttons["gridItem.Plain.pdf"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        check("pdfPage", "1 / 3")
        window.buttons["pdfOutline"].click()
        XCTAssertTrue(app.staticTexts["pdfNoOutline"].waitForExistence(timeout: 5))
        captureWindow(window, named: "T228 无大纲仍可阅读")
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["gridItem.Locked.pdf"].click()
        check("pdfFailure", "PDF 受密码保护，请使用系统打开")
        XCTAssertFalse(window.staticTexts["pdfPage"].exists)
        captureWindow(window, named: "T228 受密码保护")
        window.buttons["gridItem.Broken.pdf"].click()
        check("pdfFailure", "PDF 已损坏或格式无效")
        captureWindow(window, named: "T228 文件已损坏")
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Guide.PDF")), original)
    }
}
