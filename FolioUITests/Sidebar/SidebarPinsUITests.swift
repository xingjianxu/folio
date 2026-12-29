import XCTest

@MainActor
final class SidebarPinsUITests: XCTestCase {
    func testCompactPinsSurviveRelaunchAndRevealTheOriginalFile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["A.txt", "Cover.txt"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try Data().write(to: folder.appending(path: "Other.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let files = window.outlineRows.staticTexts
        let cover = files["Cover.txt"]
        XCTAssertTrue(cover.waitForExistence(timeout: 8), window.debugDescription)
        cover.click()
        window.menuButtons["manualOrderMenu"].click()
        app.menuItems["置顶所选"].click()
        let pin = window.buttons["sidebar.pin.Cover.txt"]
        XCTAssertTrue(pin.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertEqual(pin.label, "Cover.txt")
        let root = "sidebar." + Data(fixture.directory.path.utf8).base64EncodedString()
        let home = window.buttons.matching(NSPredicate(format: "identifier == %@", root)).firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 3))
        XCTAssertEqual(pin.frame.height, home.frame.height, accuracy: 1)
        XCTAssertLessThan(files["A.txt"].frame.midY, cover.frame.midY)
        XCTAssertFalse(window.images["pinnedBadge.Cover.txt"].exists)
        let header = window.buttons["sidebar.section.pins"]
        header.click()
        XCTAssertTrue(pin.waitForNonExistence(timeout: 3))
        header.click()
        XCTAssertTrue(pin.waitForExistence(timeout: 3))
        app.terminate()
        app.launch()
        XCTAssertTrue(pin.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertTrue(files["Photos"].waitForExistence(timeout: 6))
        files["Photos"].doubleClick()
        XCTAssertTrue(files["Other.txt"].waitForExistence(timeout: 5))
        XCTAssertFalse(cover.exists)
        pin.rightClick()
        XCTAssertTrue(app.menuItems["打开"].exists)
        app.menuItems["打开所在文件夹并选中"].click()
        let selected = window.outlineRows.containing(.staticText, identifier: "Cover.txt").firstMatch
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 6), window.debugDescription)
        pin.rightClick()
        app.menuItems["取消置顶"].click()
        XCTAssertTrue(pin.waitForNonExistence(timeout: 4))
        XCTAssertTrue(selected.isSelected)
        XCTAssertLessThan(files["A.txt"].frame.midY, cover.frame.midY)
    }

    func testShowAllExpandsCompactPinsInPlace() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for index in 1...6 {
            try Data().write(to: fixture.directory.appending(path: "File-\(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["File-1.txt"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        app.typeKey("a", modifierFlags: .command)
        window.menuButtons["manualOrderMenu"].click()
        app.menuItems["置顶所选"].click()
        let toggle = window.links["sidebar.pins.showAll"]
        let last = window.buttons["sidebar.pin.File-6.txt"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertFalse(last.exists)
        toggle.click()
        XCTAssertTrue(last.waitForExistence(timeout: 4))
        toggle.click()
        XCTAssertTrue(last.waitForNonExistence(timeout: 4))
        XCTAssertTrue(first.exists)
    }
}
