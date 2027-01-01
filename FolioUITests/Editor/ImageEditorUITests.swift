import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class ImageEditorUITests: XCTestCase {
    func testCropPreviewCancelAndSaveThroughGallery() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Tiles.png")
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0.4, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        context.setFillColor(red: 0, green: 0.4, blue: 1, alpha: 1)
        context.fill(CGRect(x: 200, y: 0, width: 200, height: 300))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let original = try Data(contentsOf: file)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["Tiles.png"]
        XCTAssertTrue(first.waitForExistence(timeout: 8), "初始文件未显示")
        resizeWindow(window, toWidth: 900)
        first.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        let edit = window.buttons["editImage"]
        XCTAssertTrue(edit.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists, "初始画廊未标记只读")
        captureWindow(window, named: "T240 画廊默认只读")
        edit.click()
        let dimensions = app.staticTexts["imageEditDimensions"]
        let save = app.buttons["imageEditSave"]
        let rotate = app.buttons["imageEditRotate"]
        XCTAssertTrue(dimensions.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(dimensions.value as? String, "400 × 300")
        XCTAssertFalse(save.isEnabled)
        rotate.click()
        XCTAssertEqual(dimensions.value as? String, "300 × 400")
        let keep = app.buttons["继续编辑"]
        app.typeKey("q", modifierFlags: .command)
        XCTAssertFalse(keep.exists)
        quitFolio(in: app)
        XCTAssertTrue(keep.waitForExistence(timeout: 5), "退出确认未弹出，\(app.debugDescription)")
        keep.click()
        XCTAssertEqual(dimensions.value as? String, "300 × 400")
        app.buttons["imageEditCancel"].click()
        XCTAssertTrue(dimensions.waitForNonExistence(timeout: 3), "取消编辑后仍显示编辑器")
        XCTAssertEqual(try Data(contentsOf: file), original)

        edit.click()
        XCTAssertTrue(dimensions.waitForExistence(timeout: 6), "编辑器未能重新载入原图")
        let canvas = app.images["imageEditCanvas"]
        XCTAssertTrue(canvas.exists, app.debugDescription)
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.25))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.75))
        start.click(forDuration: 0.2, thenDragTo: end)
        captureWindow(window, named: "T240 拖动裁剪框")
        rotate.click()
        let result = try XCTUnwrap(dimensions.value as? String)
        let size = result.components(separatedBy: " × ").compactMap(Int.init)
        XCTAssertEqual(size.count, 2)
        XCTAssertEqual(Double(size[0]), 150, accuracy: 3)
        XCTAssertEqual(Double(size[1]), 200, accuracy: 3)
        app.descendants(matching: .any)["imageEditPreview"].firstMatch.click()
        captureWindow(window, named: "T240 旋转预览橙上蓝下")
        XCTAssertEqual(try Data(contentsOf: file), original)
        save.click()
        if !dimensions.waitForNonExistence(timeout: 3), app.staticTexts["图片已保存"].exists {
            app.buttons["好"].firstMatch.click()
        }
        XCTAssertTrue(dimensions.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(window.staticTexts["previewDimensions"].waitForExistence(timeout: 5), "图片保存后预览区未恢复，当前文件 \(window.outlineRows.staticTexts.allElementsBoundByIndex.map(\.value))")
        XCTAssertEqual(window.staticTexts["previewDimensions"].value as? String, result)
        captureWindow(window, named: "T240 替换原图并刷新预览")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let saved = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(saved.width, size[0])
        XCTAssertEqual(saved.height, size[1])

        edit.click()
        XCTAssertTrue(dimensions.waitForExistence(timeout: 6), "编辑器未能重新载入原图")
        rotate.click()
        let draft = dimensions.value as? String
        try original.write(to: file)
        save.click()
        XCTAssertTrue(app.staticTexts["未能保存图片"].waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(window, named: "T240 外部更改拒绝覆盖")
        app.buttons["好"].firstMatch.click()
        XCTAssertEqual(dimensions.value as? String, draft)
        app.buttons["imageEditCancel"].click()
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
