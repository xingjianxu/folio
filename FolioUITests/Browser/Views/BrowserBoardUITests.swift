import XCTest

@MainActor
final class BrowserBoardUITests: XCTestCase {
    func testMemberDragKeyboardFailureAndReadOnly() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let photo = fixture.directory.appending(path: "Cover.jpg")
        let bytes = Data("board fixture".utf8)
        try bytes.write(to: photo)
        try fixture.start()
        try fixture.seedBoardProject()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Cover.jpg"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let project = window.buttons["sidebar.collection.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]
        XCTAssertTrue(project.waitForExistence(timeout: 6), window.debugDescription)
        func drag(_ source: XCUIElement, to target: XCUIElement) {
            let center = CGVector(dx: 0.5, dy: 0.5)
            source.coordinate(withNormalizedOffset: center).click(
                forDuration: 0.3, thenDragTo: target.coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.6
            )
        }
        drag(row, to: project)
        project.click()
        XCTAssertTrue(window.buttons["collectionEditRule"].waitForExistence(timeout: 6))
        XCTAssertTrue(row.waitForExistence(timeout: 6), window.debugDescription)
        row.click()
        func show(_ title: String) {
            let menu = window.menuButtons["browserViewMenu"]
            XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            menu.click()
            app.menuItems[title].click()
        }
        show("看板")
        let card = window.descendants(matching: .any)["boardCard.Cover.jpg"].firstMatch
        func expectCount(_ lane: String, _ count: String) {
            let element = window.staticTexts["boardCount." + lane]
            let text = NSPredicate(format: "label == %@ OR value == %@", count, count)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: text, object: element)], timeout: 5),
                           .completed, window.debugDescription)
        }
        XCTAssertTrue(card.waitForExistence(timeout: 6), window.debugDescription)
        expectCount("未设置", "1")
        drag(card, to: window.staticTexts["待审"])
        expectCount("待审", "1")
        expectCount("未设置", "0")
        captureWindow(window, named: "T212 拖入待审")
        card.click()
        app.typeKey(.rightArrow, modifierFlags: .option)
        expectCount("定稿", "1")
        expectCount("待审", "0")
        captureWindow(window, named: "T212 键盘移到定稿")
        show("列表")
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Cover.jpg").firstMatch
            .wait(for: \.isSelected, toEqual: true, timeout: 5))
        show("看板")
        expectCount("定稿", "1")

        try fixture.withLockedLibrary {
            card.click()
            app.typeKey(.leftArrow, modifierFlags: .option)
            XCTAssertTrue(window.descendants(matching: .any)["boardError"].waitForExistence(timeout: 6), window.debugDescription)
        }
        expectCount("定稿", "1")
        captureWindow(window, named: "T212 写入失败修改后仍在定稿")
        window.descendants(matching: .any)["boardField"].firstMatch.click()
        app.menuItems["审核"].click()
        XCTAssertTrue(window.descendants(matching: .any)["boardReadOnly"].waitForExistence(timeout: 5))
        drag(card, to: window.staticTexts["通过"])
        card.click()
        app.typeKey(.rightArrow, modifierFlags: .option)
        expectCount("未设置", "1")
        expectCount("通过", "0")
        XCTAssertFalse(window.descendants(matching: .any)["boardError"].exists)
        captureWindow(window, named: "T212 只读审核字段拒绝拖动与键盘修改")
        XCTAssertEqual(try Data(contentsOf: photo), bytes)
    }
}
