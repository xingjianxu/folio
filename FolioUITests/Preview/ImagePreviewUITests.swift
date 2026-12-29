import ImageIO
import UniformTypeIdentifiers
import XCTest

// Minimal little-endian DNG. The reduced RGB image has red on the left,
// blue on the right, while the full-size Bayer sensor is entirely black.
private func sampleDNG(embedded: Bool) -> Data {
    var data = Data(count: 1024)
    func put<T: FixedWidthInteger>(_ n: T, at offset: Int) {
        withUnsafeBytes(of: n.littleEndian) { data.replaceSubrange(offset..<(offset + $0.count), with: $0) }
    }
    typealias Tag = (UInt16, UInt16, UInt32, UInt32)
    func ifd(at offset: Int, _ tags: [Tag]) {
        put(UInt16(tags.count), at: offset)
        for (index, tag) in tags.enumerated() {
            let start = offset + 2 + index * 12
            put(tag.0, at: start)
            put(tag.1, at: start + 2)
            put(tag.2, at: start + 4)
            put(tag.3, at: start + 8)
        }
    }
    data.replaceSubrange(0..<8, with: [0x49, 0x49, 42, 0, 8, 0, 0, 0])
    let camera: [Tag] = [
        (271, 2, 6, 650), (272, 2, 8, 660), (274, 3, 1, 6),
        (50706, 1, 4, 0x401), (50707, 1, 4, 0x101), (50708, 2, 8, 660), (50721, 10, 9, 680),
        (50728, 5, 3, 760), (50778, 3, 1, 21)
    ]
    let preview: [Tag] = [
        (254, 4, 1, 1), (256, 4, 1, 128), (257, 4, 1, 64), (258, 3, 3, 640), (259, 3, 1, 1), (262, 3, 1, 2),
        (273, 4, 1, 1024), (277, 3, 1, 3),
        (278, 4, 1, 64), (279, 4, 1, 24576), (284, 3, 1, 1), (330, 4, 1, 384)
    ]
    let sensor: [Tag] = [
        (254, 4, 1, 0), (256, 4, 1, 512), (257, 4, 1, 256), (258, 3, 1, 16), (259, 3, 1, 1), (262, 3, 1, 32803),
        (273, 4, 1, embedded ? 25600 : 1024), (277, 3, 1, 1), (278, 4, 1, 256), (279, 4, 1, 262144), (284, 3, 1, 1),
        (33421, 3, 2, 0x20002), (33422, 1, 4, 0x02010100)
    ]
    ifd(at: 8, (camera + (embedded ? preview : sensor)).sorted { $0.0 < $1.0 })
    if embedded { ifd(at: 384, sensor) }
    data.replaceSubrange(640..<646, with: [8, 0, 8, 0, 8, 0])
    data.replaceSubrange(650..<655, with: "Folio".utf8)
    data.replaceSubrange(660..<667, with: "TestCam".utf8)
    for n in 0..<9 {
        put(UInt32(n % 4 == 0 ? 1 : 0), at: 680 + n * 8)
        put(UInt32(1), at: 684 + n * 8)
    }
    for n in 0..<6 { put(UInt32(1), at: 760 + n * 4) }
    if embedded {
        for _ in 0..<64 {
            for _ in 0..<64 { data.append(contentsOf: [255, 0, 0]) }
            for _ in 0..<64 { data.append(contentsOf: [0, 0, 255]) }
        }
    }
    data.append(Data(count: 262144))
    return data
}

@MainActor
final class ImagePreviewUITests: XCTestCase {
    // Information can extend outside the 900 × 480 window in a separate popover.
    private func captureInformation(_ app: XCUIApplication, named name: String) {
        let panel = app.popovers.firstMatch
        let shot = XCTAttachment(screenshot: panel.exists ? panel.screenshot() : XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testHistogramAndPickingAcrossZoomTransparencyAndBounds() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let png = fixture.directory.appending(path: "Swatches.png")
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 50, y: 0, width: 100, height: 200))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 150, y: 0, width: 50, height: 200))
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let original = try Data(contentsOf: png)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["Swatches.png"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        first.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        let image = window.images["previewImage.Swatches.png"]
        XCTAssertTrue(image.waitForExistence(timeout: 8))
        window.buttons["previewImageInfo"].click()
        XCTAssertTrue(app.descendants(matching: .any)["previewHistogram"].firstMatch.waitForExistence(timeout: 5),
                      app.debugDescription)
        captureInformation(app, named: "T224 红绿透明样本直方图")
        let panel = app.popovers.firstMatch
        let height = panel.frame.height
        XCTAssertGreaterThan(height, 0)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        window.buttons["previewImageInfo"].click()
        XCTAssertTrue(app.descendants(matching: .any)["previewHistogram"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(panel.frame.height, height, accuracy: 1)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        let picker = window.buttons["previewColorPicker"]
        picker.click()
        let prompt = window.staticTexts["previewColorPrompt"]
        let sample = window.staticTexts["previewColorSample"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 4))
        let center = image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let offset = image.frame.height * 0.375
        func expectSample(_ hex: String) {
            XCTAssertTrue(sample.waitForExistence(timeout: 3), window.debugDescription)
            XCTAssertTrue((sample.value as? String)?.contains(hex) == true, sample.debugDescription)
        }
        center.hover()
        expectSample("#FF0000")
        captureWindow(window, named: "T224 红色色块取样")
        center.withOffset(CGVector(dx: -offset, dy: 0)).hover()
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        XCTAssertFalse(sample.exists)
        captureWindow(window, named: "T224 透明区域清空")
        center.withOffset(CGVector(dx: offset, dy: 0)).hover()
        expectSample("#00FF00")
        center.withOffset(CGVector(dx: offset * 2, dy: 0)).hover()
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        XCTAssertFalse(sample.exists)
        captureWindow(window, named: "T224 图外留白清空")
        window.buttons["previewZoomIn"].click()
        center.hover()
        expectSample("#FF0000")
        captureWindow(window, named: "T224 放大后红色不变")
        center.withOffset(CGVector(dx: offset * 2, dy: 0)).hover()
        expectSample("#00FF00")
        captureWindow(window, named: "T224 原留白位置放大后为绿色")
        window.buttons["previewZoomFit"].click()
        window.buttons["previewRotate"].click()
        center.withOffset(CGVector(dx: 0, dy: offset)).hover()
        expectSample("#00FF00")
        captureWindow(window, named: "T224 旋转后下方绿色")
        picker.hover()
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        XCTAssertFalse(sample.exists)
        picker.click()
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        XCTAssertEqual(try Data(contentsOf: png), original)
    }

    func testRawPreviewRotationTransparencyAndMissingDecoder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "A.dng")
        let raw = sampleDNG(embedded: true)
        try raw.write(to: file)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(raw as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "com.adobe.raw-image")
        let png = fixture.directory.appending(path: "B.png")
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0.5, blue: 0, alpha: 1)
        context.fillEllipse(in: CGRect(x: 60, y: 10, width: 180, height: 180))
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let original = try Data(contentsOf: png)
        try Data("invalid".utf8).write(to: fixture.directory.appending(path: "C.nef"))
        try sampleDNG(embedded: false).write(to: fixture.directory.appending(path: "D.dng"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["A.dng"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        first.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        let dimensions = window.staticTexts["previewDimensions"]
        let image = window.images["previewImage.A.dng"]
        XCTAssertTrue(image.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertEqual(dimensions.value as? String, "RAW 预览 · 256 × 512")
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        XCTAssertFalse(window.buttons["editImage"].exists)
        captureWindow(window, named: "T223 朝向修正后红上蓝下")
        window.buttons["previewImageInfo"].click()
        XCTAssertTrue(app.staticTexts["TestCam"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(app.staticTexts["64 × 128"].exists)
        captureInformation(app, named: "T223 原图和内嵌预览尺寸及相机")
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["previewRotate"].click()
        captureWindow(window, named: "T223 顺时针旋转后蓝左红右")
        window.buttons["previewZoomIn"].click()
        captureWindow(window, named: "T223 放大")
        window.buttons["previewZoomFit"].click()
        window.buttons["gridItem.B.png"].click()
        XCTAssertTrue(window.images["previewImage.B.png"].waitForExistence(timeout: 6))
        XCTAssertEqual(dimensions.value as? String, "300 × 200")
        captureWindow(window, named: "T223 透明棋盘格")
        window.menuButtons["previewBackground"].click()
        app.menuItems["黑色"].click()
        captureWindow(window, named: "T223 黑色背景")
        window.buttons["gridItem.C.nef"].click()
        let any = window.descendants(matching: .any)
        XCTAssertTrue(any["previewUnavailable"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(any["previewOpen"].firstMatch.exists)
        XCTAssertFalse(dimensions.exists)
        captureWindow(window, named: "T223 无法解码")
        window.buttons["gridItem.D.dng"].click()
        XCTAssertTrue(window.images["previewImage.D.dng"].waitForExistence(timeout: 8))
        XCTAssertEqual(dimensions.value as? String, "RAW 预览 · 256 × 512")
        captureWindow(window, named: "T223 无内嵌预览时解码黑色传感器数据")
        XCTAssertEqual(try Data(contentsOf: file), raw)
        XCTAssertEqual(try Data(contentsOf: png), original)
    }
}
