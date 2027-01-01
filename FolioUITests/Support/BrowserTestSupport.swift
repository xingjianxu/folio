import XCTest

extension XCTestCase {
    @MainActor
    func reverseNameSort(in app: XCUIApplication) {
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["反转名称排序"].click()
    }

    @MainActor
    func quitFolio(in app: XCUIApplication) {
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["退出 Folio"].click()
    }

    @MainActor
    func launchFolio(location: String? = nil, arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"] + arguments
        app.launchEnvironment["FOLIO_TEST_BROWSER_LOCATION"] = location
        app.launch()
        return app
    }

    @MainActor
    func captureWindow(_ window: XCUIElement, named name: String) {
        let frame = window.frame
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "\(name)（\(Int(frame.width)) × \(Int(frame.height)) pt）"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
