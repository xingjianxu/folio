import XCTest

@MainActor
final class PreviewRoutingUITests: XCTestCase {
    func testGalleryDirectoryTextAndUnknownFile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let directory = fixture.directory.appending(path: "Folder")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("abc".utf8).write(to: directory.appending(path: "A.txt"))
        try Data("def".utf8).write(to: directory.appending(path: "B.csv"))
        try Data("只读内容".utf8).write(to: fixture.directory.appending(path: "Notes.txt"))
        try Data([1, 2, 3]).write(to: fixture.directory.appending(path: "Unknown.folio-unknown"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 900)
        let folder = window.outlineRows.staticTexts["Folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 8))
        folder.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        let count = window.staticTexts["previewDirectoryCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertEqual(count.value as? String, "本层共 2 项")
        let any = window.descendants(matching: .any)
        XCTAssertTrue(any["previewDirectoryType.TXT"].firstMatch.exists)
        XCTAssertTrue(any["previewDirectoryType.CSV"].firstMatch.exists)
        let usage = window.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", "实际占用")).firstMatch
        if window.buttons["计算占用"].waitForExistence(timeout: 1) { window.buttons["计算占用"].click() }
        XCTAssertTrue(usage.waitForExistence(timeout: 6), window.debugDescription)
        captureWindow(window, named: "T220 本层分布和递归空间占用")

        window.buttons["gridItem.Notes.txt"].click()
        let text = window.textViews.matching(NSPredicate(format: "value == %@", "只读内容")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertFalse(count.exists)
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        captureWindow(window, named: "T220 只读文本")
        window.buttons["gridItem.Unknown.folio-unknown"].click()
        XCTAssertTrue(any["previewOpen"].firstMatch.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertFalse(text.exists)
        captureWindow(window, named: "T220 未知格式保留系统打开")
        window.buttons["gridItem.Folder"].click()
        XCTAssertTrue(count.waitForExistence(timeout: 6))
        try Data().write(to: directory.appending(path: "C.txt"))
        window.buttons["refreshPreview"].click()
        expectation(for: NSPredicate(format: "value == %@", "本层共 3 项"), evaluatedWith: count)
        waitForExpectations(timeout: 8)
    }
}
