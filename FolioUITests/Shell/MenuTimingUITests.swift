import XCTest

/// End-to-end samples include event injection, accessibility and XCTest idle waits.
/// Compare like-for-like runs on one guest, never treat them as rendering times.
@MainActor
final class MenuTimingUITests: XCTestCase {
    func testFirstAndRepeatedMenuPresentation() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: fixture.directory.appending(path: "Peer"),
                                                withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Example.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let child = window.outlineRows.staticTexts["Folder"]
        XCTAssertTrue(child.waitForExistence(timeout: 8))
        child.doubleClick()
        let file = window.outlineRows.staticTexts["Example.txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        let view = window.toolbars.firstMatch.descendants(matching: .any)["viewOptions"]
        let arrow = window.buttons["pathSiblings"]

        func sample(_ name: String, control: XCUIElement, target: XCUIElement,
                    rightClick: Bool = false, popover: Bool = false) {
            for run in 1...4 {
                XCTAssertTrue(control.wait(for: \.isHittable, toEqual: true, timeout: 4))
                let start = ProcessInfo.processInfo.systemUptime
                if rightClick { control.rightClick() } else { control.click() }
                let shown = ProcessInfo.processInfo.systemUptime
                if popover { XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 4)) }
                XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 5))
                let ready = ProcessInfo.processInfo.systemUptime
                let label = String(format: "FolioMenu %@ run=%d eventMS=%.2f readyMS=%.2f",
                                   name, run, (shown - start) * 1000, (ready - start) * 1000)
                XCTContext.runActivity(named: label) { _ in }
                app.typeKey(.escape, modifierFlags: [])
                XCTAssertTrue(target.waitForNonExistence(timeout: 3))
            }
        }

        sample("file", control: file, target: window.menuItems["打开方式"], rightClick: true)
        sample("toolbar", control: view, target: window.menuItems["反转名称排序"])
        sample("siblings", control: arrow, target: app.popovers.buttons["Peer"], popover: true)
    }
}
