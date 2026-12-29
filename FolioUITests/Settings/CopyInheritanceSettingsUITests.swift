import XCTest

final class CopyInheritanceSettingsUITests: XCTestCase {
    @MainActor
    func testCopySettingsOfferFourPreferencesAndRememberTags() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }

        let window = openCopySettings(in: app)
        let tags = window.switches["copy-inheritance-tags"]
        XCTAssertTrue(tags.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertEqual(tags.value as? Int, 1)
        for id in ["rating", "notes", "global-attributes"] {
            let field = window.switches["copy-inheritance-" + id]
            XCTAssertTrue(field.exists)
            XCTAssertEqual(field.value as? Int, 1)
        }
        XCTAssertEqual(window.switches.count, 4, window.debugDescription)
        captureWindow(window, named: "T180 四项复制继承偏好")

        tags.click()
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 0"), object: tags)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 7), .completed, window.debugDescription)
        app.terminate()
        app.launch()

        let reopened = openCopySettings(in: app)
        let persisted = reopened.switches["copy-inheritance-tags"]
        XCTAssertTrue(persisted.waitForExistence(timeout: 7))
        XCTAssertEqual(persisted.value as? Int, 0)
        captureWindow(reopened, named: "T180 重启后仍关闭标签继承")
    }

    @MainActor
    private func openCopySettings(in app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 7))
        app.typeKey(",", modifierFlags: .command)
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 7), app.debugDescription)
        settings.selectSettingsPage("复制")
        return settings
    }
}
