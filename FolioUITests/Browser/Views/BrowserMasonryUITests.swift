import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class BrowserMasonryUITests: XCTestCase {
    private func image(in folder: URL, width: Int, height: Int) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: width > height ? 0 : 0.85, green: 0.55, blue: 0.65, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = folder.appending(path: "Photo.png")
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
    }

    private func choose(_ name: String, in app: XCUIApplication) {
        let menu = app.windows.firstMatch.menuButtons["browserViewMenu"]
        XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        menu.click()
        app.menuItems[name].firstMatch.click()
    }

    func testFirstDoubleClickEntersMasonryFolder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "OnlyInside.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Documents"].waitForExistence(timeout: 8))
        choose("瀑布流", in: app)
        let tile = window.buttons["gridItem.Documents"]
        XCTAssertTrue(tile.wait(for: \.isHittable, toEqual: true, timeout: 5))
        tile.doubleClick()
        let path = window.buttons["editPath"]
        expectation(for: NSPredicate(format: "value == %@", folder.path), evaluatedWith: path)
        waitForExpectations(timeout: 5)
    }

    func testFlatPhotosRetainOriginAndFallback() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let root = fixture.directory
        try image(in: root.appending(path: "East"), width: 320, height: 160)
        try image(in: root.appending(path: "West"), width: 160, height: 320)
        try Data("bad".utf8).write(to: root.appending(path: "Z.png"))
        try Data().write(to: root.appending(path: "Z.txt"))
        try Data().write(to: root.appending(path: "Z2.png"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        XCTAssertTrue(rows["West"].waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 720)
        window.toolbars.descendants(matching: .any)["viewOptions"].firstMatch.click()
        app.menuItems["平铺浏览"].click()
        XCTAssertTrue(rows["Z.png"].waitForExistence(timeout: 6))
        choose("瀑布流", in: app)
        let photos = window.buttons.matching(identifier: "gridItem.Photo.png")
        let east = photos.matching(NSPredicate(format: "label ENDSWITH %@", "/East")).firstMatch
        let west = photos.matching(NSPredicate(format: "label ENDSWITH %@", "/West")).firstMatch
        let broken = window.buttons["gridItem.Z.png"]
        let text = window.buttons["gridItem.Z.txt"]
        XCTAssertTrue(west.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(east.exists)
        expectation(for: NSPredicate { _, _ in
            east.frame.height < broken.frame.height && west.frame.height > broken.frame.height
        }, evaluatedWith: window)
        waitForExpectations(timeout: 8)
        XCTAssertEqual(broken.frame.height, text.frame.height, accuracy: 1)
        let next = window.buttons["gridItem.Z2.png"]
        XCTAssertEqual(next.frame.minX, east.frame.minX, accuracy: 1)
        XCTAssertGreaterThan(next.frame.minY, east.frame.maxY)
        XCTAssertLessThan(next.frame.minY, west.frame.maxY)
        west.click()
        XCTAssertTrue(west.isSelected)
        XCTAssertFalse(east.isSelected)
        captureWindow(window, named: "T211 同名横竖图与损坏图片")
        resizeWindow(window, toWidth: 520)
        XCTAssertTrue(west.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(west.isSelected)
        captureWindow(window, named: "T211 收窄保留竖图")
        window.buttons["flatOrigin"].click()
        let photo = window.outlineRows.containing(.staticText, identifier: "Photo.png").firstMatch
        XCTAssertTrue(photo.wait(for: \.isSelected, toEqual: true, timeout: 6))
        XCTAssertEqual(window.buttons["editPath"].value as? String, root.appending(path: "West").path)
        captureWindow(window, named: "T211 原位置")
        resizeWindow(window, toWidth: 720)
    }

    func testSearchLocatesOriginalPhoto() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "East")
        try image(in: folder, width: 320, height: 160)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let start = window.outlineRows.staticTexts["East"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.click()
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Photo")
        app.checkBoxes["fullSearchTraverse"].click()
        let hit = app.buttons["fullSearchResult.Photo.png"]
        XCTAssertTrue(hit.waitForExistence(timeout: 8))
        app.menuButtons["searchViewMenu"].click()
        app.menuItems["瀑布流"].click()
        XCTAssertTrue(hit.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(query.value as? String, "Photo")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "T211 搜索瀑布流"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        hit.click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        let photo = window.outlineRows.containing(.staticText, identifier: "Photo.png").firstMatch
        XCTAssertTrue(photo.wait(for: \.isSelected, toEqual: true, timeout: 6))
        XCTAssertEqual(window.buttons["editPath"].value as? String, folder.path)
    }

    func testPagedAnchorOnResizeAndReturnToList() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for index in 1...160 {
            try Data().write(to: fixture.directory.appending(path: "File\(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let start = window.outlineRows.staticTexts["File1.txt"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        start.click()
        app.typeKey(.end, modifierFlags: [])
        let end = window.outlineRows.containing(.staticText, identifier: "File160.txt").firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 6))
        end.click()
        choose("瀑布流", in: app)
        let selected = window.buttons["gridItem.File160.txt"]
        XCTAssertTrue(selected.wait(for: \.isHittable, toEqual: true, timeout: 6), window.debugDescription)
        XCTAssertTrue(selected.isSelected)
        captureWindow(window, named: "T211 第160项")
        resizeWindow(window, toWidth: 520)
        XCTAssertTrue(selected.wait(for: \.isHittable, toEqual: true, timeout: 5), window.debugDescription)
        XCTAssertTrue(selected.isSelected)
        captureWindow(window, named: "T211 收窄保留第160项")
        choose("列表", in: app)
        XCTAssertTrue(end.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(end.isSelected)
        resizeWindow(window, toWidth: 720)
    }
}
