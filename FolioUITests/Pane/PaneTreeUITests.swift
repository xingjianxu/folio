import XCTest

@MainActor
final class PaneTreeUITests: XCTestCase {
    func testRelaunchOneLeftTwoRightAndCloseMiddlePane() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Left", "Top", "Bottom"] {
            let child = fixture.directory.appending(path: name)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            try Data().write(to: child.appending(path: "\(name).txt"))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let rows = window.outlineRows.staticTexts
        let left = rows["Left.txt"]
        let top = rows["Top.txt"]
        let bottom = rows["Bottom.txt"]
        let marker = window.descendants(matching: .any)["activePaneMarker"]
        let dividers = window.descendants(matching: .any).matching(identifier: "paneDivider")

        func choose(_ action: String) {
            let menu = window.descendants(matching: .any)["paneDirection"]
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
            menu.click()
            XCTAssertTrue(app.menuItems[action].waitForExistence(timeout: 3))
            app.menuItems[action].click()
        }
        func enter(_ name: String) {
            XCTAssertTrue(rows[name].waitForExistence(timeout: 7), window.debugDescription)
            rows[name].doubleClick()
            XCTAssertTrue(rows[name + ".txt"].waitForExistence(timeout: 5), window.debugDescription)
        }
        func heightDivider() throws -> XCUIElement {
            try XCTUnwrap(dividers.allElementsBoundByIndex.first { $0.frame.width > $0.frame.height })
        }
        enter("Left")
        choose("向右拆分面板")
        enter("Top")
        choose("向下拆分面板")
        enter("Bottom")
        let divider = try heightDivider()
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let initial = divider.frame.midY
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 32)))
        let resized = divider.frame.midY
        let previous = resized - window.frame.minY
        XCTAssertGreaterThan(resized, initial + 20)
        XCTAssertEqual(marker.label, "当前浏览面板：面板 3")
        captureWindow(window, named: "T112 左右拆分后调整右侧上下比例")

        // Quit normally so the app flushes the final drag before relaunch.
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launch()
        XCTAssertTrue(left.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertTrue(top.waitForExistence(timeout: 5))
        XCTAssertTrue(bottom.waitForExistence(timeout: 5))
        XCTAssertLessThan(left.frame.midX, top.frame.midX)
        XCTAssertEqual(top.frame.minX, bottom.frame.minX, accuracy: 2)
        XCTAssertLessThan(top.frame.midY, bottom.frame.midY)
        let restored = try heightDivider()
        captureWindow(window, named: "T112 重启恢复三个独立目录")
        XCTAssertEqual(restored.frame.midY - window.frame.minY, previous, accuracy: 2)
        XCTAssertEqual(marker.label, "当前浏览面板：面板 3")
        XCTAssertEqual(window.staticTexts.matching(identifier: "paneTarget").count, 1)

        top.click()
        XCTAssertEqual(marker.label, "当前浏览面板：面板 2")
        choose("关闭当前面板")
        XCTAssertTrue(top.waitForNonExistence(timeout: 4))
        XCTAssertTrue(left.exists && bottom.exists)
        XCTAssertEqual(dividers.count, 1)
        XCTAssertEqual(marker.label, "当前浏览面板：右栏")
        XCTAssertEqual(left.frame.minY, bottom.frame.minY, accuracy: 2)
        captureWindow(window, named: "T112 关闭右上面板后右下接管焦点")
        window.buttons.matching(identifier: "goBack").element(boundBy: 1).click()
        XCTAssertTrue(rows["Bottom"].waitForExistence(timeout: 5))
        XCTAssertTrue(left.exists)
    }
}
