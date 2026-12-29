import XCTest

final class SidebarShellUITests: XCTestCase {
    @MainActor
    func testTogglingSidebarPreservesFilesAndSortOrder() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"]
        app.launch()
        let window = app.windows.firstMatch
        let root = window.buttons["sidebar.root"]
        XCTAssertTrue(root.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(window.descendants(matching: .any)["sidebarWorkspace"].exists)
        XCTAssertTrue(window.staticTexts["暂无集合"].exists)
        XCTAssertFalse(window.buttons["暂无集合"].exists)
        XCTAssertFalse(window.buttons["集合"].exists)
        XCTAssertTrue(window.buttons["sidebar.empty"].exists)
        XCTAssertTrue(window.buttons["sidebar.projects"].exists)

        reverseNameSort(in: app)
        let notes = window.staticTexts["Notes.md"]
        let initialX = notes.frame.minX
        let toolbarButtons = window.toolbars.buttons.allElementsBoundByIndex
        let sidebarButton = toolbarButtons.min { $0.frame.minX < $1.frame.minX }
        for isVisible in [false, true] {
            sidebarButton?.click()
            let settled = NSPredicate { _, _ in
                isVisible ? abs(notes.frame.minX - initialX) < 2 : notes.frame.minX < initialX - 100
            }
            expectation(for: settled, evaluatedWith: window)
            waitForExpectations(timeout: 5)
            let names = ["Report.pdf", "Photo 10.jpg", "Photo 2.jpg", "Notes.md"]
            let positions = names.map { window.staticTexts[$0].frame.midY }
            XCTAssertEqual(positions, positions.sorted())
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = isVisible ? "侧栏展开" : "侧栏收起"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
