import XCTest

final class FolioUITests: XCTestCase {
    @MainActor
    func testReverseSortOrder() throws {
        let app = launchBrowser()

        let notes = app.staticTexts["Notes.md"]
        let report = app.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(report.exists)
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)

        reverseNameSort(in: app)
        let reversed = NSPredicate { _, _ in
            notes.frame.midY > report.frame.midY
        }
        expectation(for: reversed, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        attachWindowScreenshot(in: app, named: "T001 - 反转名称排序")
    }

    @MainActor
    func testSameNameItemsHaveSeparateRowsInNaturalOrder() {
        let app = launchBrowser(arguments: ["--test-duplicate-browser-item"])

        let photoTen = app.staticTexts["Photo 10.jpg"]
        XCTAssertTrue(photoTen.waitForExistence(timeout: 5))

        let photos = app.staticTexts.matching(identifier: "Photo 2.jpg")
        let count = photos.count
        XCTAssertEqual(count, 2)
        guard count == 2 else { return }

        let firstPhoto = photos.element(boundBy: 0)
        let secondPhoto = photos.element(boundBy: 1)
        XCTAssertNotEqual(firstPhoto.frame.midY, secondPhoto.frame.midY)
        XCTAssertLessThan(firstPhoto.frame.midY, photoTen.frame.midY)
        XCTAssertLessThan(secondPhoto.frame.midY, photoTen.frame.midY)

        attachWindowScreenshot(in: app, named: "T001 - 两个同名行按自然序显示")
    }

    @MainActor
    private func launchBrowser(arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"] + arguments
        app.launch()
        return app
    }

    @MainActor
    private func attachWindowScreenshot(in app: XCUIApplication, named name: String) {
        let window = app.windows.firstMatch
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "\(name)（\(Int(window.frame.width)) × \(Int(window.frame.height)) pt）"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
