import XCTest

@MainActor
final class SidebarLocationsUITests: XCTestCase {
    private func drag(_ source: XCUIElement, onto target: XCUIElement, topEdge: Bool = false) {
        let center = CGVector(dx: 0.5, dy: 0.5)
        source.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.3, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: topEdge ? -0.4 : 0.5)),
            withVelocity: .slow, thenHoldForDuration: 0.4
        )
    }

    private func openEditor(_ app: XCUIApplication) {
        app.typeKey(",", modifierFlags: .command)
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.selectSettingsPage("外观")
        settings.radioButtons["侧边栏"].click()
        settings.buttons["layout.locationItems"].click()
        XCTAssertTrue(app.checkBoxes["location.toggle.desktop"].waitForExistence(timeout: 4))
    }

    private func closeEditor(_ app: XCUIApplication) {
        app.buttons["location.done"].click()
        XCTAssertTrue(app.buttons["location.done"].waitForNonExistence(timeout: 4))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.settingsWindow.waitForNonExistence(timeout: 4))
    }

    func testEditingAndDraggingLocationsPersistsAcrossSidebarModes() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Here.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let main = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        XCTAssertTrue(main.waitForExistence(timeout: 8))
        resizeWindow(main, toWidth: 720)
        let home = main.buttons["个人目录"]
        let downloads = main.buttons["下载"]
        XCTAssertTrue(home.waitForExistence(timeout: 8))
        XCTAssertLessThan(home.frame.minY, downloads.frame.minY)
        XCTAssertFalse(main.buttons["图片"].exists)

        openEditor(app)
        app.checkBoxes["location.toggle.desktop"].click()
        XCTAssertTrue(main.buttons["桌面"].waitForNonExistence(timeout: 4))
        app.checkBoxes["location.toggle.pictures"].click()
        XCTAssertTrue(main.buttons["图片"].waitForExistence(timeout: 4))
        let editor = app.sheets.firstMatch
        let before = home.frame
        drag(editor.staticTexts["下载"], onto: editor.staticTexts["个人目录"], topEdge: true)
        XCTAssertTrue(downloads.wait(for: \.frame, toEqual: before, timeout: 3),
                      "设置中拖动下载 \(downloads.frame) \(home.frame)")
        closeEditor(app)

        main.outlineRows.staticTexts["Here.txt"].click()
        let docs = main.buttons["文稿"]
        let firstRow = downloads.frame
        drag(docs, onto: downloads)
        XCTAssertTrue(docs.wait(for: \.frame, toEqual: firstRow, timeout: 3), "侧边栏中拖动文稿 \(docs.frame) \(downloads.frame)")
        main.buttons["图片"].rightClick()
        app.menuItems["隐藏“图片”"].click()
        XCTAssertTrue(main.buttons["图片"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(main.outlineRows.staticTexts["Here.txt"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 8))
        XCTAssertLessThan(docs.frame.minY, downloads.frame.minY, "侧边栏中拖动文稿")
        XCTAssertLessThan(downloads.frame.minY, home.frame.minY, "设置中拖动下载")
        XCTAssertFalse(main.buttons["桌面"].exists)
        let window = app.windows.firstMatch
        do {
            defer { resizeWindow(window, toWidth: 720) }
            resizeWindow(window, toWidth: 520)
            window.buttons["floatingSidebar"].click()
            XCTAssertTrue(app.popovers.buttons["个人目录"].waitForExistence(timeout: 4))
            XCTAssertFalse(app.popovers.buttons["桌面"].exists)
            XCTAssertLessThan(app.popovers.buttons["文稿"].frame.minY, app.popovers.buttons["下载"].frame.minY)
            app.typeKey(.escape, modifierFlags: [])
        }
        openEditor(app)
        app.buttons["location.reset"].click()
        closeEditor(app)
        XCTAssertTrue(main.buttons["桌面"].waitForExistence(timeout: 4))
        XCTAssertLessThan(home.frame.minY, downloads.frame.minY)
    }

    func testMountedVolumeCanOpenFromAnUnavailableFirstLocation() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start(initialDirectory: fixture.root.appending(path: "Missing"))
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let retry = main.buttons["retryDirectoryLoad"]
        XCTAssertTrue(retry.waitForExistence(timeout: 8))

        openEditor(app)
        app.checkBoxes["location.toggle.internalDisks"].click()
        app.checkBoxes["location.toggle.computer"].click()
        closeEditor(app)

        let rootName = try XCTUnwrap(URL(filePath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName)
        let volume = main.buttons[rootName]
        XCTAssertTrue(volume.waitForExistence(timeout: 8))
        XCTAssertTrue(retry.exists)
        volume.click()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 8))
        XCTAssertEqual(main.buttons["editPath"].value as? String, "/")
    }

    func testStartupVolumeAndRecentVisitsOpenInCurrentPane() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Here.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let main = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let rootName = try XCTUnwrap(URL(filePath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName)
        let volume = main.buttons[rootName]
        XCTAssertTrue(main.buttons["本机"].waitForExistence(timeout: 8))
        openEditor(app)
        app.checkBoxes["location.toggle.internalDisks"].click()
        XCTAssertFalse(volume.exists)
        app.checkBoxes["location.toggle.computer"].click()
        XCTAssertTrue(volume.waitForExistence(timeout: 6))
        XCTAssertFalse(main.buttons["本机"].exists)
        app.checkBoxes["location.toggle.computer"].click()
        XCTAssertTrue(main.buttons["本机"].exists)
        XCTAssertFalse(volume.exists)
        app.checkBoxes["location.toggle.computer"].click()
        XCTAssertTrue(volume.waitForExistence(timeout: 4))
        app.checkBoxes["location.toggle.recent"].click()
        closeEditor(app)
        volume.click()
        XCTAssertTrue(main.outlineRows.staticTexts["Here.txt"].waitForNonExistence(timeout: 5))
        main.buttons["sidebar.recent"].click()
        let last = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'menu.recent.'")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 6))
        last.click()
        XCTAssertTrue(main.outlineRows.staticTexts["Here.txt"].waitForExistence(timeout: 5))
    }
}
