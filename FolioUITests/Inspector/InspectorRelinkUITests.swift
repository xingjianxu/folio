import XCTest

final class InspectorRelinkUITests: XCTestCase {
    @MainActor
    func testReviewsTwoCandidatesCancelsAndExplicitlyReopensChosenFile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let origin = fixture.directory.appending(path: "Origin.txt")
        let old = fixture.directory.appending(path: "Old reference.txt")
        let first = fixture.directory.appending(path: "Candidate A.txt")
        let second = fixture.directory.appending(path: "Candidate B.txt")
        let content = Data("same candidate content".utf8)
        try Data("origin".utf8).write(to: origin)
        for file in [old, first, second] { try content.write(to: file) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let originRow = window.outlineRows.staticTexts["Origin.txt"]
        XCTAssertTrue(originRow.waitForExistence(timeout: 8), window.debugDescription)
        originRow.click()
        window.toolbars.buttons["toggleInspector"].click()

        let add = window.buttons["inspectorRelationAddField"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), window.debugDescription)
        add.click()
        let fieldName = window.textFields["inspectorRelationFieldName"]
        XCTAssertTrue(fieldName.waitForExistence(timeout: 4))
        fieldName.click()
        fieldName.typeText("Relink target")
        window.buttons["inspectorRelationSaveField"].click()
        let choose = element(window, "inspectorRelationChoose.relation.Relink target")
        XCTAssertTrue(choose.waitForExistence(timeout: 5), window.debugDescription)
        choose.click()
        let oldOption = app.menuItems["Old reference.txt"]
        XCTAssertTrue(oldOption.waitForExistence(timeout: 5), app.debugDescription)
        oldOption.click()

        let reference = window.links["inspectorRelationOpen.relation.Relink target"]
        XCTAssertTrue(reference.waitForExistence(timeout: 5))
        try FileManager.default.removeItem(at: old)
        let replacement = Data("unrelated replacement".utf8)
        try replacement.write(to: old)
        reference.click()

        let review = element(window, "inspectorRelinkReference")
        XCTAssertTrue(review.waitForExistence(timeout: 5), window.debugDescription)
        review.click()
        let oldPath = element(window, "relinkOriginalPath")
        XCTAssertTrue(oldPath.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue([oldPath.label, oldPath.value as? String ?? ""].contains { $0.contains("Old reference.txt") })
        let confirm = window.buttons["relinkConfirm"]
        XCTAssertFalse(confirm.isEnabled)
        let toggle = element(window, "relinkFingerprint")
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        toggle.click()
        addCandidate("Candidate A.txt", app: app, window: window)
        addCandidate("Candidate B.txt", app: app, window: window)
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertEqual(window.descendants(matching: .any).matching(identifier: "relinkDigest").count, 2)
        captureWindow(window, named: "T162 同内容候选等待明确选择")

        window.buttons["relinkClose"].click()
        XCTAssertTrue(oldPath.wait(for: \.exists, toEqual: false, timeout: 5))
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        let pending = window.buttons["inspectorRelinkList"]
        if !pending.isHittable {
            window.scrollViews["selectionInspectorScroll"].scroll(byDeltaX: 0, deltaY: 500)
        }
        pending.click()
        let listed = window.links.containing(NSPredicate(format: "label CONTAINS %@", "Old reference.txt")).firstMatch
        XCTAssertTrue(listed.waitForExistence(timeout: 5), window.debugDescription)
        listed.click()
        XCTAssertTrue(oldPath.waitForExistence(timeout: 5))
        addCandidate("Candidate B.txt", app: app, window: window)
        element(window, "relinkCandidate.Candidate B.txt").click()
        XCTAssertTrue(confirm.isEnabled)
        confirm.click()
        let success = element(window, "relinkSuccess")
        XCTAssertTrue(success.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue([success.label, success.value as? String ?? ""].contains {
            $0.contains("Candidate B.txt")
        }, success.debugDescription)
        captureWindow(window, named: "T162 仅确认选中的候选")
        window.buttons["relinkOpen"].click()
        let selected = window.outlineRows.containing(.staticText, identifier: "Candidate B.txt").firstMatch
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 5), window.debugDescription)
        originRow.click()
        XCTAssertTrue(reference.waitForExistence(timeout: 5))
        XCTAssertTrue(reference.label.contains("Candidate B.txt"), reference.debugDescription)
        XCTAssertEqual(try Data(contentsOf: origin), Data("origin".utf8))
        XCTAssertEqual(try Data(contentsOf: old), replacement)
        XCTAssertEqual(try Data(contentsOf: first), content)
        XCTAssertEqual(try Data(contentsOf: second), content)
    }

    @MainActor
    private func addCandidate(_ name: String, app: XCUIApplication, window: XCUIElement) {
        let menu = element(window, "relinkAddCandidate")
        XCTAssertTrue(menu.waitForExistence(timeout: 5), window.debugDescription)
        menu.click()
        let choice = app.menuItems[name]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.click()
        XCTAssertTrue(element(window, "relinkCandidate.\(name)").waitForExistence(timeout: 5), window.debugDescription)
    }

    @MainActor
    private func element(_ window: XCUIElement, _ id: String) -> XCUIElement {
        window.descendants(matching: .any)[id].firstMatch
    }
}
