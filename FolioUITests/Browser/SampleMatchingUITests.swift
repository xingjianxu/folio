import XCTest

final class SampleMatchingUITests: XCTestCase {
    @MainActor
    func testPinyinAndScatteredHighlightsInAlbum() {
        let app = launchFolio(location: "album")
        let window = app.windows.firstMatch
        let project = window.staticTexts["Project.pdf"]
        let photo = window.staticTexts["旅行照片.jpg"]
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        let total = window.outlineRows.count
        project.click()
        app.typeText("lxzp")
        XCTAssertTrue(project.waitForNonExistence(timeout: 3))
        XCTAssertTrue(photo.exists)
        XCTAssertEqual(window.outlineRows.count, 1)
        captureWindow(window, named: "T022 拼音首字母命中旅行照片")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(project.waitForExistence(timeout: 3))
        XCTAssertEqual(window.outlineRows.count, total)
        photo.click()
        app.typeText("prj")
        XCTAssertTrue(photo.waitForNonExistence(timeout: 3))
        XCTAssertTrue(project.exists)
        XCTAssertEqual(window.outlineRows.count, 1)
        captureWindow(window, named: "T022 Project 非连续高亮")
    }
}
