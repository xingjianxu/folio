import AppKit
import XCTest

final class SidebarShellUITests: XCTestCase {
    @MainActor
    func testTogglingSidebarPreservesFilesAndSortOrder() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--test-sample-browser"]
        app.launch()
        let window = app.windows.firstMatch
        let root = window.buttons["sidebar.root"]
        XCTAssertTrue(root.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(window.descendants(matching: .any)["sidebarWorkspace"].exists)
        XCTAssertTrue(window.staticTexts["暂无集合"].exists)
        XCTAssertFalse(window.buttons["暂无集合"].exists)
        XCTAssertFalse(window.buttons["集合"].exists)
        XCTAssertTrue(window.buttons["sidebar.empty"].exists)
        XCTAssertTrue(window.buttons["sidebar.projects"].exists)

        reverseNameSort(in: app)
        let notes = window.staticTexts["Notes.md"]
        let initialX = notes.frame.minX
        let toolbarButtons = window.toolbars.buttons.allElementsBoundByIndex
        let sidebarButton = toolbarButtons.min { $0.frame.minX < $1.frame.minX }
        for isVisible in [false, true] {
            sidebarButton?.click()
            let settled = NSPredicate { _, _ in
                isVisible ? abs(notes.frame.minX - initialX) < 2 : notes.frame.minX < initialX - 100
            }
            expectation(for: settled, evaluatedWith: window)
            waitForExpectations(timeout: 5)
            let names = ["Report.pdf", "Photo 10.jpg", "Photo 2.jpg", "Notes.md"]
            let positions = names.map { window.staticTexts[$0].frame.midY }
            XCTAssertEqual(positions, positions.sorted())
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = isVisible ? "侧栏展开" : "侧栏收起"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor
    func testSidebarScrollerMatchesFirstScrollAfterReactivation() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        // Keep the thumb across the midpoint of the sidebar at both scroll positions.
        let settings = #"{"version":1,"values":{"appearance.mode":"light","appearance.sidebarRowHeight":82}}"#
        try Data(settings.utf8).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch(arguments: ["-AppleShowScrollBars", "WhenScrolling"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let sidebar = window.splitGroups.firstMatch.scrollViews.firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        let frame = window.frame
        let x = sidebar.frame.maxX - frame.minX - 6
        let y = sidebar.frame.midY - frame.minY

        func brightness() throws -> CGFloat {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: window.screenshot().pngRepresentation))
            let scale = CGFloat(bitmap.pixelsWide) / frame.width
            let color = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))
            return try XCTUnwrap(color?.usingColorSpace(.sRGB)).brightnessComponent
        }

        func scrollAndMeasure(_ delta: CGFloat) throws -> CGFloat {
            window.toolbars.firstMatch.hover()
            sidebar.hover()
            sidebar.scroll(byDeltaX: 0, deltaY: delta)
            return try brightness()
        }

        let background = try brightness()
        let first = try scrollAndMeasure(-100)
        XCTAssertGreaterThan(first, 0.3)
        XCTAssertLessThan(first, background - 0.05)
        app.typeKey("h", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        let restored = try scrollAndMeasure(100)
        XCTAssertEqual(first, restored, accuracy: 0.06)
    }
}
