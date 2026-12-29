import XCTest

@MainActor
final class BrowserCanvasUITests: XCTestCase {
    func testNamedCanvasesMoveFilesNotesAndViewportWithoutTouchingOriginal() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Photo.txt")
        let bytes = Data("Original".utf8)
        try bytes.write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.containing(.staticText, identifier: "Photo.txt").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        let menu = window.menuButtons["browserViewMenu"]
        func save(_ title: String) {
            menu.click()
            app.menuItems["另存视图…"].click()
            let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "视图名称")).firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            field.click()
            field.typeText(title)
            app.buttons["保存"].click()
            XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        }
        func drag(_ target: XCUIElement, by delta: CGVector, from start: CGVector = CGVector(dx: 0.5, dy: 0.5)) {
            let point = target.coordinate(withNormalizedOffset: start)
            point.click(forDuration: 0.25, thenDragTo: point.withOffset(delta),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        menu.click()
        app.menuItems["画布"].click()
        let elements = window.descendants(matching: .any)
        let tile = elements["canvasFile.Photo.txt"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 5), window.debugDescription)
        save("First")
        save("Second")
        let origin = tile.frame
        drag(tile, by: CGVector(dx: 40, dy: 100))
        XCTAssertEqual(tile.frame.midY, origin.midY + 100, accuracy: 4, window.debugDescription)
        window.buttons["canvasAddNote"].click()
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "备注内容")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.click()
        field.typeText("Proof")
        app.buttons["保存"].click()
        let note = elements["canvasNote.Proof"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5), window.debugDescription)
        let before = note.frame
        drag(note, by: CGVector(dx: 40, dy: -50))
        XCTAssertEqual(note.frame.midY, before.midY - 50, accuracy: 4)
        let background = elements["canvasBackground"].firstMatch
        let moved = tile.frame
        let movedNote = note.frame
        drag(background, by: CGVector(dx: 24, dy: 14), from: CGVector(dx: 0.72, dy: 0.8))
        XCTAssertEqual(tile.frame.midX, moved.midX + 24, accuracy: 4)
        XCTAssertEqual(note.frame.midX, movedNote.midX + 24, accuracy: 4)
        window.buttons["canvasZoomIn"].click()
        XCTAssertEqual(tile.frame.width, origin.width * 1.25, accuracy: 3)
        let second = tile.frame
        captureWindow(window, named: "T215 第二张画布移动文件、备注、视口并放大")
        window.buttons["namedViewTab.First"].click()
        XCTAssertTrue(note.waitForNonExistence(timeout: 4))
        XCTAssertEqual(tile.frame.midY, origin.midY, accuracy: 2)
        XCTAssertEqual(tile.frame.width, origin.width, accuracy: 2)
        window.buttons["canvasRemove.Photo.txt"].click()
        XCTAssertTrue(tile.waitForNonExistence(timeout: 4))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        captureWindow(window, named: "T215 第一张画布移除引用")
        elements["canvasItems"].firstMatch.click()
        app.menuItems["Photo.txt"].click()
        XCTAssertTrue(tile.waitForExistence(timeout: 4))
        window.buttons["namedViewTab.Second"].click()
        XCTAssertTrue(note.waitForExistence(timeout: 4))
        XCTAssertEqual(tile.frame.midY, second.midY, accuracy: 2)
        XCTAssertEqual(tile.frame.width, second.width, accuracy: 2)
        window.buttons["canvasReveal.Photo.txt"].click()
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5), window.debugDescription)
        captureWindow(window, named: "T215 回到原位置并选中文件")
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testSearchCanvasLocatesCurrentHit() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Report.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let row = app.windows.firstMatch.outlineRows.containing(.staticText, identifier: "Report.txt").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Report")
        app.checkBoxes["fullSearchTraverse"].click()
        XCTAssertTrue(app.buttons["fullSearchResult.Report.txt"].waitForExistence(timeout: 8))
        app.menuButtons["searchViewMenu"].click()
        app.menuItems["画布"].click()
        let reveal = app.buttons["canvasReveal.Report.txt"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 4), app.debugDescription)
        let tile = app.descendants(matching: .any)["canvasFile.Report.txt"].firstMatch
        let width = tile.frame.width
        app.buttons["canvasZoomOut"].click()
        app.menuButtons["savedSearchMenu"].click()
        app.menuItems["保存搜索位置…"].click()
        app.buttons["保存"].click()
        XCTAssertTrue(app.textFields["searchViewFilter"].waitForExistence(timeout: 5))
        app.menuButtons["searchViewMenu"].click()
        app.menuItems["画布"].click()
        XCTAssertTrue(reveal.waitForExistence(timeout: 4))
        XCTAssertEqual(tile.frame.width, width * 0.75, accuracy: 3)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "T215 搜索画布回源"
        shot.lifetime = .keepAlways
        add(shot)
        reveal.click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }
}
