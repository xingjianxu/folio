import XCTest

final class AttributeInspectorUITests: XCTestCase {
    @MainActor
    func testMixedValuesSingleColumnEditReadOnlyAndConflictRecovery() {
        let app = launchFolio(arguments: ["--test-attribute-controls"])
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let photo2 = window.outlineRows.staticTexts["Photo 2.jpg"]
        let report = window.outlineRows.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5), window.debugDescription)

        // 1. Multi-select `Notes.md` + `Photo 2.jpg` and open Inspector.
        notes.click()
        XCUIElement.perform(withKeyModifiers: .command) {
            photo2.click()
        }
        window.toolbars.buttons["toggleInspector"].click()

        let attrSection = window.descendants(matching: .any)["inspectorAttributesSection"]
        XCTAssertTrue(attrSection.waitForExistence(timeout: 3), window.debugDescription)

        // Verify mixed-value indicators and read-only badge are rendered.
        XCTAssertTrue(attrSection.staticTexts["inspectorAttrMixed.rating"].waitForExistence(timeout: 3))
        XCTAssertTrue(attrSection.staticTexts["inspectorAttrMixed.notes"].exists)
        XCTAssertTrue(attrSection.descendants(matching: .any)["inspectorAttrReadOnly.source_format"].exists)
        captureWindow(window, named: "T170 多选混合值与只读字段")

        // 2. Edit ONLY `rating` to 5 stars -> `notes` stays mixed, `rating` reads back after reselection.
        let fiveStar = attrSection.buttons["inspectorAttrRating.rating.5"]
        if !fiveStar.isHittable {
            window.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -300)
        }
        XCTAssertTrue(fiveStar.waitForExistence(timeout: 3))
        fiveStar.click()
        XCTAssertTrue(attrSection.staticTexts["inspectorAttrMixed.rating"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(attrSection.staticTexts["inspectorAttrMixed.notes"].exists)

        // Switch selection to Report.pdf and back to Notes.md -> rating persisted as 5 stars.
        report.click()
        notes.click()
        let selectedFive = attrSection.buttons["inspectorAttrRating.rating.5"]
        XCTAssertTrue(selectedFive.waitForExistence(timeout: 3))
        XCTAssertEqual(selectedFive.value as? String, "已选")

        // Clear rating cleanly.
        let clearRating = attrSection.buttons["inspectorAttrClear.rating"]
        XCTAssertTrue(clearRating.waitForExistence(timeout: 3))
        clearRating.click()
        XCTAssertEqual(selectedFive.value as? String, "未选")
        captureWindow(window, named: "T170 修改并清空评分")

        // 3. Simulate concurrent external update on `notes` while editing draft -> conflict banner preserves draft.
        let notesInput = attrSection.textFields["inspectorAttrInput.notes"]
        if !notesInput.exists {
            // Multiline TextField may be exposed as textView on macOS.
            let notesView = attrSection.textViews["inspectorAttrInput.notes"]
            XCTAssertTrue(notesView.waitForExistence(timeout: 3), attrSection.debugDescription)
            notesView.click()
            notesView.typeKey("a", modifierFlags: .command)
            notesView.typeText("我的待保存草稿")
        } else {
            notesInput.click()
            notesInput.typeKey("a", modifierFlags: .command)
            notesInput.typeText("我的待保存草稿")
        }

        let simulateButton = attrSection.buttons["simulateAttributeConflict"]
        XCTAssertTrue(simulateButton.waitForExistence(timeout: 3))
        simulateButton.click()

        let saveNotes = attrSection.buttons["inspectorAttrSave.notes"]
        XCTAssertTrue(saveNotes.waitForExistence(timeout: 3))
        saveNotes.click()

        let conflictBanner = attrSection.descendants(matching: .any)["inspectorAttrConflict.notes"]
        XCTAssertTrue(conflictBanner.waitForExistence(timeout: 3), attrSection.debugDescription)
        captureWindow(window, named: "T170 写入冲突保留草稿")

        // Reapply draft onto the latest version -> conflict clears and draft persists.
        let retryButton = attrSection.buttons["attributeConflictRetry.notes"]
        XCTAssertTrue(retryButton.waitForExistence(timeout: 3))
        retryButton.click()
        XCTAssertTrue(conflictBanner.waitForNonExistence(timeout: 3))
        captureWindow(window, named: "T170 冲突恢复后应用草稿")
    }
}
