import XCTest

final class BrowserFilterUITests: XCTestCase {
    @MainActor
    func testFilterQuickFindEscapeAndEditorIsolation() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        app.typeText("pho")
        let query = window.staticTexts["filterQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 2), window.debugDescription)
        XCTAssertEqual(query.value as? String, "pho")
        XCTAssertEqual(window.outlineRows.count, 2)
        XCTAssertFalse(notes.exists)
        XCTAssertFalse(window.outlineRows.allElementsBoundByIndex.contains(where: \.isSelected))
        captureWindow(window, named: "T021 按 pho 过滤")
        window.buttons["toggleQuickFind"].click()
        XCTAssertTrue(notes.waitForExistence(timeout: 2))
        XCTAssertEqual(window.outlineRows.count, 4)
        XCTAssertTrue(window.outlineRows.element(boundBy: 1).isSelected)
        captureWindow(window, named: "T021 在完整列表定位 Photo")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(query.waitForNonExistence(timeout: 2))
        XCTAssertTrue(window.outlineRows.element(boundBy: 0).isSelected)
        captureWindow(window, named: "T021 Esc 恢复原选区")
        window.buttons["editPath"].click()
        let field = window.textFields["pathEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("photo")
        XCTAssertFalse(query.exists)
        XCTAssertEqual(window.outlineRows.count, 4)
        notes.click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.buttons["editPath"].isHittable)
    }

    @MainActor
    func testEscapeFromEmptyResultsRestoresScrollAndSelection() {
        let app = launchFolio(arguments: ["--test-scroll-browser-items"])
        let window = app.windows.firstMatch
        let notes = window.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.click()
        app.typeKey(.end, modifierFlags: [])
        let last = window.staticTexts["Sample 40.txt"]
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 3))
        last.click()
        let previous = last.frame.midY
        app.typeText("xyz")
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForExistence(timeout: 2))
        XCTAssertEqual(window.outlineRows.count, 0)
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertEqual(window.staticTexts["filterQuery"].value as? String, "xy")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForNonExistence(timeout: 2))
        XCTAssertTrue(last.isHittable)
        XCTAssertEqual(last.frame.midY, previous, accuracy: 2)
        captureWindow(window, named: "T021 无匹配时退出并回到最后一行")
    }
}
