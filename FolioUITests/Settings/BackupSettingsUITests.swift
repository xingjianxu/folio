import XCTest

final class BackupSettingsUITests: XCTestCase {
    @MainActor
    func testClientConfigurationPreviewCancelAndSelectiveRestore() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let file = fixture.root.appending(path: "preferences.json")
        try Data("""
            {"format":"folio-native-configuration","version":1,"windows":true,"views":{}}
            """.utf8).write(to: file)
        let app = fixture.launch()
        defer { app.terminate() }
        let settings = openSettings(in: app, tab: "配置备份")

        settings.buttons["configuration-backup-import"].click()
        choose(file, in: app)
        let preview = element("configuration-backup-preview", in: settings)
        XCTAssertTrue(preview.waitForExistence(timeout: 8), settings.debugDescription)
        captureWindow(settings, named: "T199 本机配置预览")
        settings.buttons["configuration-backup-cancel"].click()
        XCTAssertTrue(settings.buttons["configuration-backup-import"].waitForExistence(timeout: 5))
        XCTAssertFalse(element("configuration-backup-result-windows", in: settings).exists)

        settings.buttons["configuration-backup-import"].click()
        choose(file, in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8), settings.debugDescription)
        let views = settings.switches["configuration-import-views"].firstMatch
        XCTAssertEqual(settings.switches.matching(identifier: "configuration-import-views").count, 1,
                       settings.debugDescription)
        views.click()
        settings.buttons["configuration-backup-confirm"].click()
        XCTAssertTrue(element("configuration-backup-result-windows", in: settings).waitForExistence(timeout: 5),
                      settings.debugDescription)
        XCTAssertFalse(element("configuration-backup-result-views", in: settings).exists)
        captureWindow(settings, named: "T199 仅恢复窗口行为")
    }

    @MainActor
    func testLibraryArchivePreviewCancelAndConfirmedRestore() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        try fixture.seedLibrary(["fields": [], "tags": ["T199 backup tag"]])
        let app = fixture.launch()
        defer { app.terminate() }
        let settings = openSettings(in: app, tab: "数据备份")
        let file = fixture.root.appending(path: "Folio 数据备份.ndjson")
        XCTAssertTrue(element("library-backup-instance", in: settings).waitForExistence(timeout: 8),
                      settings.debugDescription)
        let records = settings.switches["library-export-records"].firstMatch
        XCTAssertEqual(records.value as? Int, 0, settings.debugDescription)
        settings.buttons["library-backup-export"].click()
        let panel = app.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5), app.debugDescription)
        go(to: fixture.root, in: app)
        let save = panel.buttons["导出"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), app.debugDescription)
        save.click()
        let published = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: file.path)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [published], timeout: 12), .completed, settings.debugDescription)

        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("T199 backup tag"))
        app.terminate()
        let target = try LiveBrowserFixture()
        defer { target.cleanUp() }
        try target.start()
        let receiver = target.launch()
        defer { receiver.terminate() }
        let restore = openSettings(in: receiver, tab: "数据备份")
        let preview = element("library-backup-review", in: restore)
        let chooseArchive = restore.buttons["library-backup-import"]
        chooseArchive.click()
        choose(file, in: receiver)
        let previewButton = restore.buttons["library-backup-preview"]
        XCTAssertTrue(previewButton.waitForExistence(timeout: 6), restore.debugDescription)
        previewButton.click()
        XCTAssertTrue(preview.waitForExistence(timeout: 10), restore.debugDescription)
        XCTAssertFalse(element("library-backup-result", in: restore).exists)
        restore.scrollViews["library-backup-settings"].scroll(byDeltaX: 0, deltaY: -480)
        captureWindow(restore, named: "T199 资料库恢复预览")
        restore.buttons["library-backup-cancel"].click()
        XCTAssertTrue(chooseArchive.waitForExistence(timeout: 5))
        XCTAssertFalse(element("library-backup-result", in: restore).exists)

        chooseArchive.click()
        choose(file, in: receiver)
        XCTAssertTrue(previewButton.waitForExistence(timeout: 6), restore.debugDescription)
        previewButton.click()
        XCTAssertTrue(preview.waitForExistence(timeout: 10), restore.debugDescription)
        restore.buttons["library-backup-confirm"].click()
        XCTAssertTrue(element("library-backup-result", in: restore).waitForExistence(timeout: 10),
                      restore.debugDescription)
        XCTAssertTrue(restore.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "已补回 1", "已补回 1")
        ).firstMatch.waitForExistence(timeout: 5), restore.debugDescription)
        restore.scrollViews["library-backup-settings"].scroll(byDeltaX: 0, deltaY: 480)
        captureWindow(restore, named: "T199 资料库确认后恢复")
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 7))
        app.typeKey(",", modifierFlags: .command)
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 7), app.debugDescription)
        settings.selectSettingsPage(tab)
        return settings
    }

    @MainActor
    private func element(_ id: String, in window: XCUIElement) -> XCUIElement {
        window.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func choose(_ file: URL, in app: XCUIApplication) {
        let panel = app.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5), app.debugDescription)
        go(to: file, in: app)
        let open = panel.buttons["选择备份"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        open.click()
    }

    @MainActor
    private func go(to url: URL, in app: XCUIApplication) {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let path = app.textFields["PathTextField"].firstMatch
        XCTAssertTrue(path.waitForExistence(timeout: 5), app.debugDescription)
        path.typeText(url.path)
        path.typeKey(.return, modifierFlags: [])
    }
}
