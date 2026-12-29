import XCTest

final class InspectorFormulaUITests: XCTestCase {
    @MainActor
    func testFormulaIsConfiguredInLiveInspectorAndUpdatesAfterBaseValueEdit() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data("photo".utf8).write(to: fixture.directory.appending(path: "Photo.jpg"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let photo = window.outlineRows.staticTexts["Photo.jpg"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8), window.debugDescription)
        photo.click()
        window.toolbars.buttons["toggleInspector"].click()
        let three = window.buttons["inspectorAttrRating.rating.3"]
        XCTAssertTrue(three.waitForExistence(timeout: 5), window.debugDescription)
        three.click()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "已选"), object: three)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
        let add = window.buttons["inspectorAddFormula"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()

        let name = window.textFields["inspectorFormulaName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), window.debugDescription)
        name.click()
        name.typeText("Double")
        let expression = window.descendants(matching: .any)["inspectorFormulaExpression"].firstMatch
        XCTAssertTrue(expression.waitForExistence(timeout: 5))
        expression.click()
        expression.typeText(#"field("rating") * 2"#)
        let save = window.buttons["inspectorSaveFormula"]
        save.click()

        let result = window.staticTexts["inspectorFormulaResult.formula.Double"]
        XCTAssertTrue(result.waitForExistence(timeout: 6), window.debugDescription)
        expectText("6", in: result)
        captureWindow(window, named: "T178 公式计算为六")

        let five = window.buttons["inspectorAttrRating.rating.5"]
        five.click()
        expectText("10", in: result)
        captureWindow(window, named: "T178 修改基础评分重新计算")

        let edit = window.buttons["inspectorEditFormula.formula.Double"]
        edit.click()
        XCTAssertTrue(expression.waitForExistence(timeout: 5))
        expression.click()
        expression.typeKey("a", modifierFlags: .command)
        expression.typeText("4 / 0")
        save.click()
        expectText("不能除以零", in: result)
        captureWindow(window, named: "T178 公式字段显示除零错误")
    }

    private func expectText(_ text: String, in element: XCUIElement) {
        let predicate = NSPredicate(format: "label == %@ OR value == %@", text, text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, element.debugDescription)
    }
}
