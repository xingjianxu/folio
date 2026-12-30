import XCTest

final class BrowserFileListUITests: XCTestCase {
    @MainActor
    func testSortingKeepsContentBelowHeaderWithoutSummary() {
        let app = launchFolio(arguments: ["--test-sort-group-items", "-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let assets = rows["Assets"]
        let notes = rows["Notes.md"]
        let report = rows["Report.pdf"]
        XCTAssertTrue(assets.waitForExistence(timeout: 5))
        resizeWindow(window, toWidth: 720)
        let initialY = assets.frame.midY
        let sizeHeader = window.fileHeader("大小")
        let sortSummary = window.buttons["activeSortSummary"]

        sizeHeader.click()
        XCTAssertLessThan(report.frame.midY, notes.frame.midY)
        XCTAssertFalse(sortSummary.exists)
        XCTAssertEqual(assets.frame.midY, initialY, accuracy: 1)

        sizeHeader.click()
        XCTAssertLessThan(notes.frame.midY, report.frame.midY)
        XCTAssertFalse(sortSummary.exists)
        XCTAssertEqual(assets.frame.midY, initialY, accuracy: 1)

        let viewMenu = window.menuButtons["browserViewMenu"]
        for title in ["图标网格", "紧凑排列", "画廊", "瀑布流", "分栏浏览"] {
            viewMenu.click()
            app.menuItems[title].click()
            if title == "分栏浏览" {
                XCTAssertTrue(assets.waitForExistence(timeout: 5))
                XCTAssertFalse(sizeHeader.exists)
            } else {
                XCTAssertTrue(window.staticTexts[title].waitForExistence(timeout: 5))
            }
            XCTAssertFalse(sortSummary.exists, title)
        }
    }

    @MainActor
    func testMetadataAndNarrowNameColumn() {
        let app = launchFolio(arguments: ["--test-long-browser-item", "-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let longName = window.staticTexts["Illustration Print Production Artwork for Spring Catalog Final Version.jpeg"]
        XCTAssertTrue(longName.waitForExistence(timeout: 5))
        // A prior test may have left the window wide enough to fit every
        // column even after opening the inspector.
        resizeWindow(window, toWidth: 720)
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let photo = window.outlineRows.staticTexts["Photo 2.jpg"]
        XCTAssertEqual(photo.frame.midY - notes.frame.midY, 20, accuracy: 1, "默认文件列表应保持 20 点行距")
        for title in ["名称", "类型", "大小", "修改时间"] {
            XCTAssertTrue(window.fileHeader(title).isHittable, title)
        }
        for title in ["JPEG", "PDF"] {
            XCTAssertTrue(window.staticTexts[title].exists, title)
        }
        XCTAssertEqual(window.staticTexts.matching(identifier: "—").count, 2)
        XCTAssertEqual(window.fileHeader("类型").frame.minX + 5, window.staticTexts["JPEG"].frame.minX, accuracy: 2)
        captureWindow(window, named: "T019 文件属性与占位")

        window.buttons["toggleInspector"].click()
        XCTAssertTrue(window.fileHeader("修改时间").wait(for: \.isHittable, toEqual: false, timeout: 3))
        XCTAssertTrue(window.staticTexts["windowInspectorTitle"].waitForExistence(timeout: 3))
        XCTAssertTrue(longName.isHittable)
        XCTAssertTrue(window.fileHeader("名称").exists)
        captureWindow(window, named: "T019 检查器展开后长文件名")
    }
}
