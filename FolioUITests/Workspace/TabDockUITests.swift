import XCTest

@MainActor
final class TabDockUITests: XCTestCase {
    private func drag(_ tab: XCUIElement, to end: XCUICoordinate, preview: String? = nil) {
        let timer = preview.map { name in
            Timer.scheduledTimer(withTimeInterval: 1.7, repeats: false) { _ in
                MainActor.assumeIsolated {
                    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                    attachment.name = name
                    attachment.lifetime = .keepAlways
                    XCTContext.runActivity(named: "拖动预览") { $0.add(attachment) }
                }
            }
        }
        defer { timer?.invalidate() }
        tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click(
            forDuration: 0.2, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: preview == nil ? 0.3 : 2.1
        )
    }

    func testDockLocationAfterInvalidDropPreservesSelectionAndHistory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Left", "Right"] {
            let child = fixture.directory.appending(path: name)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            try Data(name.utf8).write(to: child.appending(path: "\(name).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        let dividers = window.descendants(matching: .any).matching(identifier: "paneDivider")
        func enter(_ name: String) {
            XCTAssertTrue(rows[name].waitForExistence(timeout: 7))
            rows[name].doubleClick()
            XCTAssertTrue(rows[name + ".txt"].waitForExistence(timeout: 5))
        }
        enter("Left")
        window.buttons["newLocationTab"].click()
        enter("Right")
        let row = window.outlineRows.containing(.staticText, identifier: "Right.txt").firstMatch
        row.click()
        let tab = tabs["Right"]
        let id = tab.identifier
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6))
        drag(tab, to: tab.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        XCTAssertEqual(dividers.count, 0)
        XCTAssertEqual(tabs.count, 2)
        drag(tab, to: center, preview: "T114 中央松手取消")
        XCTAssertEqual(dividers.count, 0)
        XCTAssertEqual(tabs.count, 2)
        XCTAssertEqual(tab.identifier, id)
        XCTAssertTrue(row.isSelected)
        captureWindow(window, named: "T114 取消后仍为单栏")
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.6))
        drag(tab, to: edge, preview: "T114 右侧停靠预览")
        captureWindow(window, named: "T114 右侧停靠后")
        XCTAssertTrue(dividers.firstMatch.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(dividers.count, 1)
        XCTAssertEqual(tabs.count, 2)
        XCTAssertTrue(rows["Left.txt"].waitForExistence(timeout: 5))
        XCTAssertLessThan(rows["Left.txt"].frame.midX, rows["Right.txt"].frame.midX)
        XCTAssertTrue(row.isSelected)
        window.buttons.matching(identifier: "goBack").element(boundBy: 1).click()
        XCTAssertTrue(rows["Right"].waitForExistence(timeout: 5))
        XCTAssertTrue(rows["Left.txt"].exists)
        window.buttons.matching(identifier: "goForward").element(boundBy: 1).click()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isSelected)
        captureWindow(window, named: "T114 前进后恢复选区")

        let add = window.buttons.matching(identifier: "newLocationTab").element(boundBy: 1)
        add.click()
        XCTAssertTrue(rows["Left"].waitForExistence(timeout: 5))
        let bottom = window.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.91))
        drag(tabs["Right"], to: bottom, preview: "T114 跨栏停靠到左下方")
        XCTAssertTrue(dividers.element(boundBy: 1).waitForExistence(timeout: 5))
        XCTAssertEqual(tabs.count, 3)
        XCTAssertTrue(row.isSelected)
        XCTAssertGreaterThan(rows["Right.txt"].frame.midY, rows["Left.txt"].frame.midY)
        XCTAssertLessThan(rows["Right.txt"].frame.midX, rows["Left"].frame.midX)
        captureWindow(window, named: "T114 跨栏移动非活动标签后保留邻栏和选区")
    }

    func testDropInSecondWindowActivatesReceivingPane() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let front = app.windows.firstMatch
        XCTAssertTrue(front.buttons["sidebar.cover"].waitForExistence(timeout: 5))
        // Set up two nonoverlapping windows even after a 900 pt preview test.
        resizeWindow(front, toWidth: 720)
        front.buttons["sidebar.cover"].click()
        let destination = app.windows.containing(.staticText, identifier: "封面草稿.pdf").firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.windows.element(boundBy: 1).waitForExistence(timeout: 5))
        resizeWindow(front, toWidth: 720)
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()

        front.buttons["newLocationTab"].click()
        front.buttons["sidebar.album"].click()
        let photo = "旅行照片.jpg"
        front.outlineRows.staticTexts[photo].click()
        let tabs = front.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertLessThanOrEqual(front.frame.maxX, destination.frame.minX)
        // The 56 pt docking zone starts at the pane, after the sidebar.
        let edge = destination.outlines.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5))
        drag(tabs.element(boundBy: 1), to: edge)
        let row = destination.outlineRows.containing(.staticText, identifier: photo).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isSelected)
        XCTAssertLessThan(row.frame.midX, destination.staticTexts["封面草稿.pdf"].frame.midX)
        XCTAssertEqual(front.identifier, destination.identifier)
        XCTAssertEqual(app.windows.count, 2)
        XCTAssertTrue(app.windows.element(boundBy: 1).staticTexts["Report.pdf"].exists)
        captureWindow(destination, named: "T114 跨窗口停靠左侧后聚焦原标签")
    }
}
