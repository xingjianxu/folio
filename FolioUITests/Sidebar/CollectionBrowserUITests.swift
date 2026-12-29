import XCTest

@MainActor
final class CollectionBrowserUITests: XCTestCase {
    func testReferenceDropRuleRemovalRestoreAndCommandNavigation() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Reference.txt")
        let original = Data("collection reference".utf8)
        try original.write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows.staticTexts
        let sourceFile = rows["Reference.txt"]
        XCTAssertTrue(sourceFile.waitForExistence(timeout: 8))
        let newCollection = window.buttons["newCollection"]
        XCTAssertTrue(newCollection.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        newCollection.click()
        let nameField = app.textFields["collectionName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.typeText("Art Board")
        app.buttons["saveCollection"].click()
        let ruleButton = window.buttons["collectionEditRule"]
        XCTAssertTrue(ruleButton.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(window.staticTexts["此集合为空"].exists)
        let target = window.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "sidebar.collection.", "Art Board")
        ).firstMatch
        XCTAssertTrue(target.exists, window.debugDescription)
        let rootID = Data(fixture.directory.path.utf8).base64EncodedString()
        let root = window.buttons.matching(NSPredicate(format: "identifier == %@", "sidebar." + rootID)).firstMatch
        root.click()
        XCTAssertTrue(sourceFile.waitForExistence(timeout: 6))
        let center = CGVector(dx: 0.5, dy: 0.5)
        sourceFile.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.2, thenDragTo: target.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.7
        )
        XCTAssertTrue(sourceFile.exists)
        target.coordinate(withNormalizedOffset: center).click()
        XCTAssertTrue(ruleButton.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(sourceFile.waitForExistence(timeout: 6), window.debugDescription)
        sourceFile.click()

        let pin = window.buttons["collectionPinMember"]
        XCTAssertTrue(pin.waitForExistence(timeout: 3), window.debugDescription)
        pin.click()
        let pinned = window.buttons["sidebar.pin.Reference.txt"]
        XCTAssertTrue(pinned.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(window.images["pinnedBadge.Reference.txt"].exists)
        captureWindow(window, named: "T174 集合引用与置顶")
        sourceFile.rightClick()
        app.menuItems["取消置顶"].click()
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 5))
        app.typeKey("p", modifierFlags: [.option, .command])
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))

        ruleButton.click()
        let ruleValue = app.textFields["collectionRuleValue"]
        XCTAssertTrue(ruleValue.waitForExistence(timeout: 3))
        ruleValue.click()
        ruleValue.typeText("Reference")
        app.buttons["saveCollectionRule"].click()
        XCTAssertTrue(ruleValue.waitForNonExistence(timeout: 5))
        XCTAssertTrue(sourceFile.waitForExistence(timeout: 5))
        sourceFile.click()
        let remove = window.buttons["collectionRemoveMember"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), window.debugDescription)
        remove.click()
        XCTAssertTrue(sourceFile.waitForNonExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try Data(contentsOf: file), original)
        let other = window.buttons["collectionOtherReferences"]
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        other.click()
        let restore = app.buttons["collectionRestoreReference"]
        XCTAssertTrue(restore.waitForExistence(timeout: 3))
        captureWindow(window, named: "T174 动态成员进入排除清单")
        restore.click()
        XCTAssertTrue(sourceFile.waitForExistence(timeout: 6))

        root.click()
        XCTAssertTrue(ruleButton.waitForNonExistence(timeout: 5))
        app.typeKey("k", modifierFlags: .command)
        let command = app.textFields["commandQuery"]
        XCTAssertTrue(command.waitForExistence(timeout: 3))
        command.typeText(":Art Board")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "Art Board")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(ruleButton.waitForExistence(timeout: 5))
        XCTAssertTrue(sourceFile.exists)
        XCTAssertEqual(try Data(contentsOf: file), original)
        captureWindow(window, named: "T174 通过冒号入口打开集合")
    }
}
