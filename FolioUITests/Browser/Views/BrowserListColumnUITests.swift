import XCTest

@MainActor
final class BrowserListColumnUITests: XCTestCase {
    func testBoardAndListShareValuesAndFilteredMemberLeavesOnlyAfterSave() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Cover.jpg")
        let bytes = Data("column fixture".utf8)
        try bytes.write(to: file)
        try fixture.start()
        try fixture.seedLibrary([
            "project": "三星",
            "predicate": #"{"version":1,"predicate":{"op":"attribute","attribute":{"scope":{"kind":"global"},"field_key":"rating"},"condition":{"cmp":"eq","value":{"type":"rating","value":3}}}}"#,
            "fields": [
                ["key": "formula.Double", "title": "双倍分", "type": "formula", "formula": #"field("rating") * 2"#, "readOnly": true],
                ["key": "status", "title": "状态", "type": "single_select", "project": true, "options": ["待审", "定稿"]]
            ]
        ])
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.containing(.staticText, identifier: "Cover.jpg").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        func show(_ title: String) {
            let menu = window.menuButtons["browserViewMenu"]
            XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 6))
            menu.click()
            app.menuItems[title].click()
        }
        func addColumns(_ names: [String]) {
            show("列表列设置…")
            for name in names {
                let choice = app.buttons["addColumn." + name]
                XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
                choice.click()
            }
            if names.count > 1 {
                app.buttons["moveColumnLeft.评分"].click()
            }
            captureWindow(window, named: "T257 选择属性列")
            app.buttons["saveListColumns"].click()
        }
        func value(_ text: String) -> XCUIElement {
            let element = row.staticTexts[text].firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            return element
        }
        func rate(_ stars: Int) {
            let button = app.buttons["inspectorAttrRating.rating.\(stars)"]
            XCTAssertTrue(button.waitForExistence(timeout: 6), app.debugDescription)
            button.click()
        }
        addColumns(["评分", "双倍分"])
        value("—").click()
        rate(3)
        XCTAssertLessThan(value("3 星").frame.midX, value("6").frame.midX)
        value("6").click()
        XCTAssertFalse(app.buttons["inspectorAttrRating.rating.3"].exists)
        captureWindow(window, named: "T257 列表评分与只读公式")
        let project = window.buttons["sidebar.collection.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]
        project.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(window.buttons["collectionEditRule"].waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertTrue(row.waitForExistence(timeout: 6), window.debugDescription)
        show("看板")
        let card = window.descendants(matching: .any)["boardCard.Cover.jpg"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 6), window.debugDescription)
        card.click()
        app.typeKey(.rightArrow, modifierFlags: .option)
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "待审"), object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 6), .completed, window.debugDescription)
        captureWindow(window, named: "T257 看板更新状态")
        show("列表")
        _ = value("待审")
        for visible in [false, true] {
            window.fileHeader("名称").rightClick()
            window.menuItems["属性列"].hover()
            let status = window.menuItems["项目 · 状态"]
            XCTAssertTrue(status.waitForExistence(timeout: 5), window.debugDescription)
            status.click()
            let text = row.staticTexts["待审"].firstMatch
            XCTAssertTrue(visible ? text.waitForExistence(timeout: 5) : text.waitForNonExistence(timeout: 5))
        }
        addColumns(["评分"])
        _ = value("3 星")
        value("待审").click()
        let status = app.descendants(matching: .any)["inspectorAttrSelect.project.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(window, named: "T257 回读待审并打开单字段编辑")
        try fixture.withLockedLibrary {
            status.click()
            app.menuItems["定稿"].click()
            XCTAssertTrue(app.staticTexts["listAttributeError"].waitForExistence(timeout: 6), app.debugDescription)
        }
        _ = value("待审")
        XCTAssertFalse(row.staticTexts["定稿"].exists)
        captureWindow(window, named: "T257 写入失败后保留待审")
        app.typeKey(.escape, modifierFlags: [])
        value("3 星").click()
        rate(5)
        let notice = window.staticTexts["评分已更新，「Cover.jpg」已不符合当前集合或筛选条件。"]
        XCTAssertTrue(notice.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertFalse(row.exists)
        captureWindow(window, named: "T257 评分变更后离开动态集合")
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
