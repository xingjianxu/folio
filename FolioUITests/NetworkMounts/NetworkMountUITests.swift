import XCTest

final class NetworkMountUITests: XCTestCase {
    @MainActor
    func testNetworkSettingsSaveReopenAndEditWithoutConnecting() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["浏览"].click()
        app.menuItems["网络连接…"].firstMatch.click()
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        app.activate()
        XCTAssertTrue(window.buttons["network-add"].wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        window.buttons["network-add"].click()
        let host = app.textFields["network-host"]
        XCTAssertTrue(host.waitForExistence(timeout: 6), app.debugDescription)
        host.click()
        host.typeText("test.invalid")
        app.buttons["network-save"].click()
        XCTAssertTrue(window.buttons["network-connect-test.invalid"].waitForExistence(timeout: 6), window.debugDescription)
        captureWindow(window, named: "网络连接与组件状态")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 8))
        app.typeKey(",", modifierFlags: .command)
        let reopened = app.settingsWindow
        reopened.selectSettingsPage("网络连接")
        let edit = reopened.buttons["network-edit-test.invalid"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8), reopened.debugDescription)
        edit.click()
        XCTAssertTrue(host.waitForExistence(timeout: 4))
        XCTAssertEqual(host.value as? String, "test.invalid")
        let name = app.textFields["network-name"]
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Office")
        app.buttons["network-save"].click()
        XCTAssertTrue(reopened.buttons["network-connect-Office"].waitForExistence(timeout: 6), reopened.debugDescription)
    }
}
