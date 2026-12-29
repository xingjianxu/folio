import XCTest

@MainActor
final class BrowserColumnUITests: XCTestCase {
    func testThirdLevelToFirstReplacesBranchAndPreservesActionSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Alpha/Photos", "Beta/Empty"] {
            try FileManager.default.createDirectory(at: fixture.directory.appending(path: name),
                                                    withIntermediateDirectories: true)
        }
        for name in ["Alpha/Photos/Old.jpg", "Beta/New.txt"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let alpha = window.outlineRows.staticTexts["Alpha"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 8))
        // The VM may have saved the previous test window against the right edge.
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }
        alpha.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["分栏浏览"].click()
        let photos = window.buttons["columnItem.Photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 5), window.debugDescription)
        photos.click()
        let old = window.buttons["columnItem.Old.jpg"]
        XCTAssertTrue(old.waitForExistence(timeout: 5), window.debugDescription)
        old.click()
        func selected(_ name: String) -> Bool {
            let row = window.outlineRows.containing(.staticText, identifier: name).firstMatch
            return row.wait(for: \.isSelected, toEqual: true, timeout: 5)
        }
        XCTAssertTrue(selected("Old.jpg"), window.debugDescription)
        XCTAssertFalse(window.descendants(matching: .any)["paneDivider"].firstMatch.exists)
        captureWindow(window, named: "T209 三层目录选中 Old.jpg")
        window.buttons["columnItem.Beta"].click()
        let new = window.buttons["columnItem.New.txt"]
        XCTAssertTrue(new.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(selected("Beta"))
        XCTAssertFalse(photos.exists)
        XCTAssertFalse(window.outlineRows.staticTexts["Old.jpg"].exists)
        captureWindow(window, named: "T209 首列改选 Beta 后移除旧分支")
        window.buttons["columnItem.Empty"].click()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        XCTAssertTrue(selected("Empty"))
        captureWindow(window, named: "T209 第二列选中 Empty 后展示空目录")
        let file = window.outlineRows.containing(.staticText, identifier: "New.txt").firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(selected("New.txt"), window.debugDescription)
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForNonExistence(timeout: 5))
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["列表"].click()
        XCTAssertTrue(selected("New.txt"))
        XCTAssertFalse(window.buttons["columnItem.Alpha"].exists)
        captureWindow(window, named: "T209 切回列表保留文件选区")
    }
}
