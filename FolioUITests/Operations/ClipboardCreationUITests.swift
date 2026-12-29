import AppKit
import XCTest

@MainActor
final class ClipboardCreationUITests: XCTestCase {
    func testExplicitTextAndImageCreationWithConflictAndUnsupportedClipboard() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let original = fixture.directory.appending(path: "Draft.txt")
        try Data("original".utf8).write(to: original)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Draft.txt"].waitForExistence(timeout: 8))

        let board = NSPasteboard.general
        board.clearContents()
        defer { board.clearContents() }
        XCTAssertTrue(board.writeObjects([original as NSURL]))
        app.typeKey("n", modifierFlags: [.command, .option])
        let toggle = app.checkBoxes["useClipboard"]
        let name = app.textFields["itemName"]
        let confirm = app.buttons["confirmItemName"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertFalse(toggle.isEnabled)
        captureWindow(window, named: "T097 剪贴板为文件时禁用")

        let text = "第一行 🌅\r\nsecond line\n"
        board.clearContents()
        XCTAssertTrue(board.setString(text, forType: .string))
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        toggle.click()
        XCTAssertFalse(app.checkBoxes["batchCreation"].isEnabled)
        name.click()
        app.typeText("Draft")
        XCTAssertTrue(app.staticTexts["将创建 Draft.txt"].waitForExistence(timeout: 4), app.debugDescription)
        captureWindow(window, named: "T097 确认文本格式与目标名")
        confirm.click()
        XCTAssertTrue(app.staticTexts["itemNameError"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        captureWindow(window, named: "T097 重名保留原件")
        board.clearContents()
        name.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Notes")
        confirm.click()
        XCTAssertTrue(window.outlineRows.staticTexts["Notes.txt"].waitForExistence(timeout: 6))
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Notes.txt")), Data(text.utf8))

        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32))
        var pixel = [0, 0, 255, 255]
        bitmap.setPixel(&pixel, atX: 0, y: 0)
        board.clearContents()
        XCTAssertTrue(board.setData(try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), forType: .png))
        app.typeKey("n", modifierFlags: [.command, .option])
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        toggle.click()
        name.click()
        app.typeText("Blue")
        XCTAssertTrue(app.staticTexts["将创建 Blue.png"].waitForExistence(timeout: 4), app.debugDescription)
        captureWindow(window, named: "T097 确认 PNG 图片与目标名")
        confirm.click()
        XCTAssertTrue(window.outlineRows.staticTexts["Blue.png"].waitForExistence(timeout: 6))
        let data = try Data(contentsOf: fixture.directory.appending(path: "Blue.png"))
        XCTAssertTrue(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: data))
        var actual = [Int](repeating: 0, count: decoded.samplesPerPixel)
        decoded.getPixel(&actual, atX: 0, y: 0)
        XCTAssertEqual(actual, pixel)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted(),
                       ["Blue.png", "Draft.txt", "Notes.txt"])
        captureWindow(window, named: "T097 新文件与原件并存")
    }
}
