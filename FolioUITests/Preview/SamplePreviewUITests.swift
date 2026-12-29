import XCTest

final class SamplePreviewUITests: XCTestCase {
    @MainActor
    func testArrowNavigationPlaceholderAndReturnToOriginalRow() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        app.typeKey(.space, modifierFlags: [])
        let title = app.staticTexts["previewTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Notes.md")
        XCTAssertTrue(app.staticTexts["旅行随记"].exists)
        captureWindow(window, named: "T025 文本")
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertEqual(title.value as? String, "Report.pdf", app.debugDescription)
        XCTAssertTrue(app.staticTexts["暂无预览"].exists)
        captureWindow(window, named: "T025 文件占位")
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertEqual(title.value as? String, "Photo 2.jpg")
        XCTAssertFalse(app.staticTexts["暂无预览"].exists)
        captureWindow(window, named: "T025 向前换项")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.outlineRows.element(boundBy: 0).isSelected)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(window.outlineRows.element(boundBy: 1).isSelected, window.debugDescription)
        captureWindow(window, named: "T025 恢复原行后向下移动")
    }

    @MainActor
    func testSpaceTogglesPreviewWithoutClearingFilter() {
        let app = launchFolio(location: "album")
        let window = app.windows.firstMatch
        let photo = window.staticTexts["旅行照片.jpg"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        photo.click()
        app.typeText("jpg")
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForExistence(timeout: 3))
        app.typeKey(.space, modifierFlags: [])
        let title = app.staticTexts["previewTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(title.value as? String, "旅行照片.jpg")
        captureWindow(window, named: "T025 过滤后预览旅行照片")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(window.staticTexts["filterQuery"].value as? String, "jpg")
        XCTAssertTrue(window.outlineRows.firstMatch.isSelected)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForNonExistence(timeout: 3))
    }
}
