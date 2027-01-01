import ImageIO
import XCTest

@MainActor
final class VideoFrameUITests: XCTestCase {
    func testStepDragCaptureAndResolveConflict() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "MediaSignal.mp4", withExtension: nil))
        let movie = fixture.directory.appending(path: "MediaSignal.mp4")
        try FileManager.default.copyItem(at: source, to: movie)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 900)
        let row = window.outlineRows.staticTexts["MediaSignal.mp4"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        let strip = window.descendants(matching: .any)["videoFilmstrip"].firstMatch
        let next = window.buttons["videoNextFrame"]
        let previous = window.buttons["videoPreviousFrame"]
        let capture = window.buttons["videoCapture"]
        let submit = app.buttons["videoExportSubmit"]
        XCTAssertTrue(next.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertTrue(strip.exists, window.debugDescription)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        next.click()
        captureWindow(window, named: "T226 下一帧")
        XCTAssertEqual(strip.label, "视频预览条，0.500 秒", window.debugDescription)
        previous.click()
        XCTAssertEqual(strip.label, "视频预览条，0.000 秒")
        let start = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let end = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: end)
        XCTAssertEqual(strip.label, "视频预览条，7.500 秒")
        next.click()
        XCTAssertEqual(strip.label, "视频预览条，7.500 秒")
        captureWindow(window, named: "T226 拖动到尾帧并停留")
        capture.click()
        XCTAssertTrue(submit.waitForExistence(timeout: 6), app.debugDescription)
        let file = fixture.directory.appending(path: "MediaSignal - 7.500s.png")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        captureWindow(window, named: "T226 确认导出尾帧")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(submit.waitForNonExistence(timeout: 4))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        capture.click()
        XCTAssertTrue(submit.waitForExistence(timeout: 6))
        submit.click()
        XCTAssertTrue(submit.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(window.buttons["gridItem.MediaSignal - 7.500s.png"].waitForExistence(timeout: 8), window.debugDescription)
        let saved = try Data(contentsOf: file)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(saved as CFData, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
        XCTAssertEqual(frame.width, 160)
        captureWindow(window, named: "T226 新建截图并保留视频")
        capture.click()
        XCTAssertTrue(submit.waitForExistence(timeout: 6))
        let field = app.textFields["videoExportName"]
        field.click()
        app.typeKey("a", modifierFlags: .command)
        field.typeText("MediaSignal - 7.500s")
        XCTAssertFalse(app.windows["Quick Look"].exists)
        XCTAssertEqual(field.value as? String, "MediaSignal - 7.500s")
        submit.click()
        let jobs = window.buttons["jobStatus"]
        XCTAssertTrue(jobs.wait(for: \.label, toEqual: "等待决定 1", timeout: 8), app.debugDescription)
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        let skip = app.buttons["skipConflict.0"]
        XCTAssertTrue(skip.waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(window, named: "T226 同名冲突进入队列")
        skip.click()
        XCTAssertTrue(skip.waitForNonExistence(timeout: 6))
        XCTAssertEqual(try Data(contentsOf: file), saved)
        XCTAssertEqual(try Data(contentsOf: movie), try Data(contentsOf: source))
    }
}
