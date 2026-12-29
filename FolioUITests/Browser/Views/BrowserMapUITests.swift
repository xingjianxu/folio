import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class BrowserMapUITests: XCTestCase {
    private func photo(at file: URL, lat: Double = 35.68, lon: Double = 139.76) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.15, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString,
                                                                        1, nil))
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: abs(lat), kCGImagePropertyGPSLatitudeRef: lat < 0 ? "S" : "N",
            kCGImagePropertyGPSLongitude: abs(lon), kCGImagePropertyGPSLongitudeRef: lon < 0 ? "W" : "E"
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return try Data(contentsOf: file)
    }

    func testLocationsGroupAndRevealOriginalWithoutWriting() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Bay.jpg")
        let original = try photo(at: file)
        _ = try photo(at: fixture.directory.appending(path: "Bridge.jpg"))
        _ = try photo(at: fixture.directory.appending(path: "Park.jpg"), lat: 35.45, lon: 139.64)
        try Data().write(to: fixture.directory.appending(path: "Notes.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.containing(.staticText, identifier: "Bay.jpg").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["地图"].click()
        let card = window.buttons["mapFile.Bay.jpg"]
        XCTAssertTrue(card.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertEqual(card.value as? String, "35.68000°, 139.76000°")
        XCTAssertFalse(window.buttons["mapFile.Notes.txt"].exists)
        let summary = window.staticTexts["mapSummary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 6))
        XCTAssertEqual(summary.value as? String, "2 处 · 3 项 · 1 项无位置", window.debugDescription)
        let pin = window.descendants(matching: .any)["mapPin.2"].firstMatch
        captureWindow(window, named: "T216 两处位置、同址聚合")
        XCTAssertTrue(pin.waitForExistence(timeout: 5), window.debugDescription)
        pin.click()
        XCTAssertTrue(window.buttons["mapShowAll"].waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertFalse(window.buttons["mapFile.Park.jpg"].exists)
        captureWindow(window, named: "T216 点击同址标记选中两项")
        window.buttons["mapShowAll"].click()
        card.click()
        captureWindow(window, named: "T216 点选单项")
        window.buttons["mapReveal.Bay.jpg"].click()
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5), window.debugDescription)
        captureWindow(window, named: "T216 回源选中")
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testNoGPSAndMapUnavailableOfferList() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Notes.txt")
        let bytes = Data("Unchanged".utf8)
        try bytes.write(to: file)
        try fixture.start()
        let app = fixture.launch(arguments: ["--test-map-unavailable"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.containing(.staticText, identifier: "Notes.txt").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["地图"].click()
        XCTAssertTrue(window.staticTexts["没有可用位置"].waitForExistence(timeout: 6), window.debugDescription)
        captureWindow(window, named: "T216 无位置")
        window.buttons["mapList"].click()
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
        let image = fixture.directory.appending(path: "Bay.jpg")
        let original = try photo(at: image)
        XCTAssertTrue(window.staticTexts["Bay.jpg"].waitForExistence(timeout: 8))
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["地图"].click()
        XCTAssertTrue(window.staticTexts["底图不可用"].waitForExistence(timeout: 6), window.debugDescription)
        captureWindow(window, named: "T216 地图不可用")
        window.buttons["mapList"].click()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try Data(contentsOf: image), original)
    }

    func testSearchMapUsesCurrentHitAndRevealsOriginal() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        _ = try photo(at: fixture.directory.appending(path: "Hill.jpg"), lat: -34, lon: -58.375)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let row = app.windows.firstMatch.outlineRows.containing(.staticText, identifier: "Hill.jpg").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Hill")
        app.checkBoxes["fullSearchTraverse"].click()
        XCTAssertTrue(app.buttons["fullSearchResult.Hill.jpg"].waitForExistence(timeout: 8))
        app.menuButtons["searchViewMenu"].click()
        app.menuItems["地图"].click()
        let card = app.buttons["mapFile.Hill.jpg"]
        XCTAssertTrue(card.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(card.value as? String, "-34.00000°, -58.37500°")
        card.click()
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "T216 搜索位置"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["mapReveal.Hill.jpg"].click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }
}
