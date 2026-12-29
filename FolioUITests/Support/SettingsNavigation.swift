import XCTest

extension XCUIApplication {
    @MainActor var settingsWindow: XCUIElement {
        windows.containing(.textField, identifier: "settings-query").firstMatch
    }
}

extension XCUIElement {
    @MainActor func selectSettingsPage(_ name: String) {
        let item = descendants(matching: .any)["settings-page-" + name].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 4), debugDescription)
        item.click()
    }
}
