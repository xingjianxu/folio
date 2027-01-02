import XCTest

final class BrowserDirectoryUITests: XCTestCase {
    @MainActor
    func testLocalizedFolderKeepsItsRealPathWhenOpened() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Examples.localized")
        let translations = folder.appending(path: ".localized")
        try FileManager.default.createDirectory(at: translations, withIntermediateDirectories: true)
        try #""Examples" = "示例目录";"#.write(to: translations.appending(path: "zh_CN.strings"),
                                           atomically: true, encoding: .utf16)
        try #""Examples" = "Sample Folder";"#.write(to: translations.appending(path: "en.strings"),
                                                   atomically: true, encoding: .utf16)
        let nested = folder.appending(path: "Nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data().write(to: nested.appending(path: "Inside.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let translated = rows["示例目录"]
        guard translated.waitForExistence(timeout: 8) else { return XCTFail("列表未显示中文目录名") }
        translated.doubleClick()
        guard rows["Nested"].waitForExistence(timeout: 5) else { return XCTFail("未打开本地化目录") }
        let crumbs = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'breadcrumb.'"))
        XCTAssertTrue(crumbs["示例目录"].waitForExistence(timeout: 5))
        XCTAssertEqual(window.buttons["editPath"].value as? String, folder.path)
        rows["Nested"].doubleClick()
        XCTAssertTrue(rows["Inside.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(crumbs["示例目录"].exists)
        XCTAssertEqual(window.buttons["editPath"].value as? String, nested.path)
    }

    @MainActor
    func testExternalWriteBurstRefreshesRowsAndKeepsSelection() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let nested = fixture.directory.appending(path: "Nested/Build/Output")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data().write(to: fixture.directory.appending(path: "A Selected.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let selected = window.outlineRows.containing(.staticText, identifier: "A Selected.txt").firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        selected.click()
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 5))

        for index in 0..<100 {
            try Data([1]).write(to: nested.appending(path: "Build-\(index).txt"))
            try Data([1]).write(to: fixture.directory.appending(path: "B Updated.txt"), options: .atomic)
        }

        let updated = window.outlineRows.staticTexts["B Updated.txt"]
        XCTAssertTrue(updated.waitForExistence(timeout: 8))
        XCTAssertTrue(selected.isSelected)
        XCTAssertFalse(window.outlineRows.staticTexts["Build-99.txt"].exists)
        try FileManager.default.moveItem(at: fixture.directory.appending(path: "B Updated.txt"),
                                         to: fixture.directory.appending(path: "B Renamed.txt"))
        XCTAssertTrue(window.outlineRows.staticTexts["B Renamed.txt"].waitForExistence(timeout: 8))
        XCTAssertFalse(updated.exists)
        XCTAssertTrue(selected.isSelected)
    }

    @MainActor
    func testEmptyDirectoryAndReadFailureShowDifferentStates() {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"]

        app.launchEnvironment["FOLIO_TEST_BROWSER_LOCATION"] = "empty"
        app.launch()
        let empty = app.staticTexts["此文件夹为空"]
        let retry = app.buttons["retryDirectoryLoad"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertFalse(retry.exists)
        attachScreenshot(of: app, named: "T002 - 空目录")
        app.terminate()

        app.launchEnvironment["FOLIO_TEST_BROWSER_LOCATION"] = "unreadable"
        app.launch()
        let failure = app.staticTexts["无法读取目录"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.exists)
        XCTAssertFalse(empty.exists)
        retry.click()
        XCTAssertTrue(failure.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "retryDirectoryLoad").count, 1)
        attachScreenshot(of: app, named: "T002 - 读取失败后重试")
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let window = app.windows.firstMatch
        guard window.exists else {
            XCTFail("Folio 窗口未出现，无法保存验收截图。")
            return
        }
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "\(name)（\(Int(window.frame.width)) × \(Int(window.frame.height)) pt）"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
