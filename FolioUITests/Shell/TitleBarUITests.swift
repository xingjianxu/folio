import AppKit
import XCTest

@MainActor
final class TitleBarUITests: XCTestCase {
    func testDoubleClickFillsAndRestoresWindow() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        try verifyWindowActions(in: app)
    }

    func testOverflowingBookmarksLeaveRoomForWindowActions() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        try seedBookmarks((1...18).map { "项目 \($0)" }, in: fixture)
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let bar = window.toolbars.firstMatch
        let overflow = bar.menuButtons["favorite.overflow"]
        XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
        captureWindow(window, named: "溢出书签")
        XCTAssertTrue(overflow.waitForExistence(timeout: 5), bar.debugDescription)
        let first = bar.buttons["项目 1"]
        XCTAssertTrue(first.isHittable)
        first.click()
        XCTAssertEqual(first.value as? String, "已折叠")
        first.scroll(byDeltaX: -180, deltaY: 0)
        XCTAssertTrue(bar.buttons["项目 5"].wait(for: \.isHittable, toEqual: true, timeout: 3))
        overflow.click()
        XCTAssertTrue(app.menuItems["项目 18"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])
        try verifyWindowActions(in: app)
        XCTAssertEqual(first.value as? String, "已折叠")
        XCTAssertTrue(bar.buttons["项目 5"].isHittable)
    }

    func testBookmarksFollowSidebarDividerAndCollapse() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        for name in ["会议记录.md", "项目草稿.txt", "设计任务.md"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try seedBookmarks(["设计", "项目", "资料"], in: fixture)
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let bar = window.toolbars.firstMatch
        let first = bar.buttons["设计"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        // The first two legacy groups each had a different single placement.
        for name in ["设计", "项目"] {
            let bookmark = bar.buttons[name]
            XCTAssertTrue(bookmark.waitForExistence(timeout: 3))
            let rowID = bookmark.identifier.replacingOccurrences(of: "favorite.toolbar.", with: "favorite.row.")
            XCTAssertTrue(window.buttons[rowID].waitForExistence(timeout: 3))
        }
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }
        let files = window.outlines.firstMatch
        let offset = first.frame.minX - files.frame.minX
        XCTAssertGreaterThanOrEqual(offset, 0)
        XCTAssertLessThan(offset, 24)
        let startX = first.frame.minX
        func dragDivider(by distance: CGFloat) {
            let divider = files.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                .withOffset(CGVector(dx: 1, dy: 0))
            divider.click(forDuration: 0.2, thenDragTo: divider.withOffset(CGVector(dx: distance, dy: 0)),
                          withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        dragDivider(by: files.frame.minX - window.frame.minX < 190 ? 45 : -45)
        let movedX = first.frame.minX
        XCTAssertGreaterThan(abs(movedX - startX), 30)
        XCTAssertEqual(movedX - files.frame.minX, offset, accuracy: 2)
        captureWindow(window, named: "调整侧边栏宽度")
        let toggle = bar.buttons.firstMatch
        if #available(macOS 26, *) {
            XCTAssertEqual(toggle.identifier, "toggleSidebar")
            XCTAssertEqual(toggle.label, "隐藏侧边栏")
            XCTAssertLessThanOrEqual(toggle.frame.maxX, files.frame.minX)
        }
        toggle.click()
        expectation(for: NSPredicate { _, _ in
            files.frame.minX < window.frame.minX + 5 && first.frame.minX < movedX - 10
        }, evaluatedWith: window)
        waitForExpectations(timeout: 4)
        if #available(macOS 26, *) {
            XCTAssertEqual(toggle.label, "显示侧边栏")
            XCTAssertLessThanOrEqual(toggle.frame.maxX, first.frame.minX)
        }
        files.hover()
        captureWindow(window, named: "收起侧边栏")
        toggle.click()
        expectation(for: NSPredicate { _, _ in
            abs(first.frame.minX - movedX) < 2 && abs(first.frame.minX - files.frame.minX - offset) < 2
        }, evaluatedWith: window)
        waitForExpectations(timeout: 4)
        dragDivider(by: startX - movedX)
        XCTAssertEqual(first.frame.minX, startX, accuracy: 2)
        bar.buttons["toggleSplitPane"].click()
        XCTAssertTrue(window.descendants(matching: .any)["paneDivider"].waitForExistence(timeout: 3))
        captureWindow(window, named: "双栏与书签")
    }

    private func seedBookmarks(_ names: [String], in fixture: LiveBrowserFixture) throws {
        let entries: [[String: Any]] = names.enumerated().map { index, name in
            ["id": UUID().uuidString, "target": ["group": [String: String]()], "name": name,
             "placements": [index.isMultiple(of: 2) ? "sidebar" : "toolbar"], "isUnavailable": false]
        }
        try JSONSerialization.data(withJSONObject: ["version": 1, "entries": entries])
            .write(to: fixture.data.appending(path: "favorites.json"))
    }

    private func verifyWindowActions(in app: XCUIApplication) throws {
        let window = app.windows.firstMatch
        let bar = window.toolbars.firstMatch
        let menu = bar.descendants(matching: .any)["viewOptions"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["重置窗口大小"].click()
        let screen = try XCTUnwrap(NSScreen.main)
        defer {
            app.menuBars.menuBarItems["测试窗口宽度"].click()
            app.menuItems["重置窗口大小"].click()
        }
        func blank() -> XCUICoordinate {
            let overflow = bar.menuButtons["favorite.overflow"]
            let left = overflow.exists ? overflow.frame.maxX : window.outlines.firstMatch.frame.minX
            let gap = menu.frame.minX - left
            XCTAssertGreaterThan(gap, 24, bar.debugDescription)
            return menu.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                .withOffset(CGVector(dx: -min(gap / 2, 36), dy: 0))
        }
        captureWindow(window, named: "原生工具栏")
        let origin = window.frame.origin
        let start = blank()
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 96, dy: 52)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        let original = window.frame
        XCTAssertGreaterThan(original.minX, origin.x + 70)
        XCTAssertGreaterThan(original.minY, origin.y + 30)
        let overflow = bar.menuButtons["favorite.overflow"]
        let initialWidth = overflow.exists ? overflow.frame.minX - original.minX : nil
        blank().doubleClick()
        let visible = screen.visibleFrame
        expectation(for: NSPredicate { _, _ in
            let frame = window.frame
            return abs(frame.width - visible.width) <= 2 && abs(frame.height - visible.height) <= 2
        }, evaluatedWith: window)
        waitForExpectations(timeout: 4)
        captureWindow(window, named: "填充窗口")
        if let initialWidth {
            XCTAssertEqual(overflow.frame.minX - window.frame.minX - initialWidth,
                           window.frame.width - original.width, accuracy: 12, bar.debugDescription)
        }
        blank().doubleClick()
        expectation(for: NSPredicate { _, _ in
            let frame = window.frame
            return abs(frame.minX - original.minX) <= 2 && abs(frame.minY - original.minY) <= 2 &&
                frame.size == original.size
        }, evaluatedWith: window)
        waitForExpectations(timeout: 4)
    }
}
