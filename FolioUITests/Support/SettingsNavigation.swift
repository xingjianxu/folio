import AppKit
import XCTest

extension XCUIApplication {
    @MainActor func selectPath(_ url: URL, confirm: String) {
        let button = buttons[confirm]
        XCTAssertTrue(button.waitForExistence(timeout: 6), debugDescription)
        typeKey("g", modifierFlags: [.command, .shift])
        let path = textFields["PathTextField"].firstMatch
        XCTAssertTrue(path.waitForExistence(timeout: 5), debugDescription)
        let board = NSPasteboard.general
        board.clearContents()
        defer { board.clearContents() }
        board.setString(url.path, forType: .string)
        path.typeKey("v", modifierFlags: .command)
        path.typeKey(.return, modifierFlags: [])
        button.click()
    }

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
