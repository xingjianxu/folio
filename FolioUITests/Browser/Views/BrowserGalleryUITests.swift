import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class BrowserGalleryUITests: XCTestCase {
    private func addImage(_ name: String, to fixture: LiveBrowserFixture, red: Bool) throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 480, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: red ? 0.9 : 0.1, green: 0.4, blue: red ? 0.1 : 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 240))
        let file = fixture.directory.appending(path: name)
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
    }

    func testStripScrollArrowSelectionUnsupportedAndDeletedImage() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try addImage("A.png", to: fixture, red: false)
        try addImage("Y.png", to: fixture, red: true)
        for index in 1...15 {
            try Data().write(to: fixture.directory.appending(path: "Item\(index).txt"))
        }
        try Data("invalid".utf8).write(to: fixture.directory.appending(path: "Z.png"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["A.png"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 720)
        first.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        let title = window.staticTexts["galleryTitle"]
        let blue = window.images["previewImage.A.png"]
        let orange = window.images["previewImage.Y.png"]
        XCTAssertTrue(blue.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertEqual(title.value as? String, "A.png")
        captureWindow(window, named: "T210 蓝图与原选区")
        let strip = window.scrollViews["galleryStrip"]
        strip.scroll(byDeltaX: -2200, deltaY: 0)
        let photo = window.buttons["gridItem.Y.png"]
        XCTAssertTrue(photo.wait(for: \.isHittable, toEqual: true, timeout: 5), window.debugDescription)
        XCTAssertTrue(blue.exists)
        photo.click()
        XCTAssertTrue(orange.waitForExistence(timeout: 8))
        XCTAssertFalse(blue.exists)
        XCTAssertEqual(title.value as? String, "Y.png")
        captureWindow(window, named: "T210 滚动后选中橙图")
        app.typeKey(.rightArrow, modifierFlags: .shift)
        let broken = window.buttons["gridItem.Z.png"]
        XCTAssertTrue(broken.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(photo.isSelected)
        XCTAssertEqual(title.value as? String, "Z.png")
        XCTAssertTrue(window.descendants(matching: .any)["previewUnavailable"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(orange.exists)
        captureWindow(window, named: "T210 范围选择与损坏图片占位")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(orange.waitForExistence(timeout: 6))
        XCTAssertFalse(broken.isSelected)
        try FileManager.default.removeItem(at: fixture.directory.appending(path: "Y.png"))
        XCTAssertTrue(photo.waitForNonExistence(timeout: 10))
        XCTAssertTrue(window.descendants(matching: .any)["galleryEmpty"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(title.exists)
        XCTAssertFalse(orange.exists)
        captureWindow(window, named: "T210 删除当前文件后清空预览")
    }

    func testSearchGalleryKeepsIndependentFocusUntilLocate() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try addImage("Photo1.png", to: fixture, red: false)
        try addImage("Photo2.png", to: fixture, red: true)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.containing(.staticText, identifier: "Photo1.png").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Photo")
        app.checkBoxes["fullSearchTraverse"].click()
        XCTAssertTrue(app.buttons["fullSearchResult.Photo2.png"].waitForExistence(timeout: 8))
        app.menuButtons["searchViewMenu"].click()
        app.menuItems["画廊"].click()
        app.buttons["galleryResult.Photo2.png"].click()
        let preview = app.images["previewImage.Photo2.png"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertGreaterThan(preview.frame.height, 40, "Image controls must leave room for the search preview")
        XCTAssertTrue(first.isSelected)
        XCTAssertEqual(query.value as? String, "Photo")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "T210 独立搜索画廊与原目录选区"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["fullSearchResult.Photo2.png"].click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        let second = window.outlineRows.containing(.staticText, identifier: "Photo2.png").firstMatch
        XCTAssertTrue(second.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }
}
