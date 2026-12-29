import XCTest

final class InspectorRelationUITests: XCTestCase {
    @MainActor
    func testFileRelationOpensMovedTargetAndPreservesDanglingReference() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let origin = fixture.directory.appending(path: "Origin.txt")
        let target = fixture.directory.appending(path: "Target.txt")
        let archive = fixture.directory.appending(path: "Archive")
        let moved = archive.appending(path: "Moved target.txt")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
        try Data("origin".utf8).write(to: origin)
        try Data("target".utf8).write(to: target)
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
        let name = window.textFields["inspectorRelationFieldName"]
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        name.click()
        name.typeText("Source link")
        window.buttons["inspectorRelationSaveField"].click()

        let choose = window.descendants(matching: .any)["inspectorRelationChoose.relation.Source link"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 5), window.debugDescription)
        choose.click()
        let option = app.menuItems["Target.txt"]
        XCTAssertTrue(option.waitForExistence(timeout: 4), app.debugDescription)
        option.click()
        let open = window.links["inspectorRelationOpen.relation.Source link"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), window.debugDescription)
        captureWindow(window, named: "T177 关联文件")

        try FileManager.default.moveItem(at: target, to: moved)
        try Data("replacement".utf8).write(to: target)
        open.click()
        let movedRow = window.outlineRows.containing(.staticText, identifier: "Moved target.txt").firstMatch
        XCTAssertTrue(movedRow.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertTrue(movedRow.wait(for: \.isSelected, toEqual: true, timeout: 5))
        let backlink = window.links["inspectorRelationBacklink"].firstMatch
        XCTAssertTrue(backlink.waitForExistence(timeout: 5), window.debugDescription)
        if !backlink.isHittable {
            window.scrollViews["selectionInspectorScroll"].scroll(byDeltaX: 0, deltaY: -290)
        }
        captureWindow(window, named: "T177 跳转到移动后的目标并显示反向引用")
        backlink.click()
        XCTAssertTrue(originRow.waitForExistence(timeout: 5))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "Origin.txt").firstMatch
            .wait(for: \.isSelected, toEqual: true, timeout: 5))

        XCTAssertTrue(open.waitForExistence(timeout: 5))
        let inspector = window.scrollViews["selectionInspectorScroll"]
        inspector.scroll(byDeltaX: 0, deltaY: -300)
        XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 4))
        try FileManager.default.removeItem(at: moved)
        open.click()
        let unavailable = window.descendants(matching: .any)["inspectorRelationUnavailable.relation.Source link"].firstMatch
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5), window.debugDescription)
        captureWindow(window, named: "T177 保留失效关联")
        XCTAssertEqual(try Data(contentsOf: target), Data("replacement".utf8))
        XCTAssertEqual(try Data(contentsOf: origin), Data("origin".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: archive.path), [])
    }
}
