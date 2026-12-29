import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class HoverPreviewUITests: XCTestCase {
    private func toggleHover(_ app: XCUIApplication, wasEnabled: Bool) {
        app.typeKey(",", modifierFlags: .command)
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 6))
        settings.selectSettingsPage("通用")
        let toggle = settings.checkBoxes["views.hoverPreview"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), settings.debugDescription)
        XCTAssertEqual(toggle.value as? Int, wasEnabled ? 1 : 0)
        toggle.click()
        XCTAssertEqual(toggle.value as? Int, wasEnabled ? 0 : 1)
        if !wasEnabled { captureWindow(settings, named: "T221 在视图设置中开启悬停预览") }
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
    }

    func testStableHoverShowsReadOnlyContentWithoutChangingSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        addTeardownBlock { @MainActor in fixture.cleanUp() }
        let directory = fixture.directory
        let folder = directory.appending(path: "Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Chapter.txt"))
        try Data("旅行随记".utf8).write(to: directory.appending(path: "Note.txt"))
        let image = try XCTUnwrap(CGContext(
            data: nil, width: 300, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        image.setFillColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)
        image.fill(CGRect(x: 0, y: 0, width: 300, height: 160))
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(
            directory.appending(path: "Photo.png") as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(image.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        var box = CGRect(x: 0, y: 0, width: 160, height: 210)
        let pdf = try XCTUnwrap(CGContext(directory.appending(path: "Book.pdf") as CFURL, mediaBox: &box, nil))
        for red in [true, false] {
            pdf.beginPDFPage(nil)
            pdf.setFillColor(red: red ? 1 : 0, green: red ? 0 : 1, blue: 0, alpha: 1)
            pdf.fillEllipse(in: box.insetBy(dx: 16, dy: 41))
            pdf.endPDFPage()
        }
        pdf.closePDF()
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        addTeardownBlock { @MainActor in app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let photo = rows.staticTexts["Photo.png"]
        let note = rows.containing(.staticText, identifier: "Note.txt").firstMatch
        let title = window.staticTexts["hoverTitle"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 720)
        note.click()
        photo.hover()
        XCTAssertFalse(title.waitForExistence(timeout: 1))
        let listThumbnail = try fixture.waitForThumbnail()
        toggleHover(app, wasEnabled: false)

        // Sweep through the photo and leave before the delay. Wait beyond
        // the deadline and check the real localFiles cache, not just the title.
        let center = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let below = center.withOffset(CGVector(dx: 0, dy: 60))
        for _ in 0..<3 {
            center.hover()
            below.hover()
        }
        XCTAssertFalse(title.waitForExistence(timeout: 1))
        XCTAssertEqual(try fixture.thumbnailEntries(), [listThumbnail])
        photo.hover()
        XCTAssertTrue(window.images["hoverImage"].waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertEqual(title.value as? String, "Photo.png")
        _ = try fixture.waitForThumbnail(after: [listThumbnail])
        XCTAssertTrue(note.isSelected)
        captureWindow(window, named: "T221 蓝色图片与原选区")
        rows.staticTexts["Folder"].hover()
        XCTAssertTrue(window.staticTexts["hoverCount"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(title.value as? String, "Folder")
        XCTAssertFalse(window.images["hoverImage"].exists)
        captureWindow(window, named: "T221 目录摘要")
        rows.staticTexts["Book.pdf"].hover()
        XCTAssertTrue(window.images["hoverImage"].waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertEqual(title.value as? String, "Book.pdf")
        captureWindow(window, named: "T221 PDF 首页为红色圆形")
        note.hover()
        XCTAssertTrue(window.staticTexts["hoverText"].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(window.staticTexts["hoverText"].value as? String, "旅行随记")
        captureWindow(window, named: "T221 只读文字")
        window.menuButtons["browserViewMenu"].hover()
        XCTAssertTrue(title.waitForNonExistence(timeout: 1))
        XCTAssertTrue(note.isSelected)
        toggleHover(app, wasEnabled: true)
        photo.hover()
        XCTAssertFalse(title.waitForExistence(timeout: 1))
        captureWindow(window, named: "T221 关闭后同一行不再出现预览")
    }
}
