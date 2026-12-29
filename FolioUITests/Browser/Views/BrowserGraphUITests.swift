import XCTest

@MainActor
final class BrowserGraphUITests: XCTestCase {
    private func link(_ app: XCUIApplication, to target: String, define: Bool = true) {
        let window = app.windows.firstMatch
        if define {
            let add = window.buttons["inspectorRelationAddField"]
            XCTAssertTrue(add.waitForExistence(timeout: 5), window.debugDescription)
            add.click()
            let name = window.textFields["inspectorRelationFieldName"]
            XCTAssertTrue(name.waitForExistence(timeout: 4))
            name.click()
            name.typeText("Reference")
            window.buttons["inspectorRelationSaveField"].click()
        }
        let choose = window.descendants(matching: .any)["inspectorRelationChoose.relation.Reference"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 6), window.debugDescription)
        choose.click()
        let item = app.menuItems[target]
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.click()
        XCTAssertTrue(window.links["inspectorRelationOpen.relation.Reference"].waitForExistence(timeout: 6))
    }

    private func openGraph(_ app: XCUIApplication) {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["windowInspectorTitle"].waitForNonExistence(timeout: 5))
        let menu = window.menuButtons["browserViewMenu"]
        XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 5))
        menu.click()
        app.menuItems["关系图"].click()
    }

    func testMutualLinksExpandOnceAndSearchRevealsNeighbor() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let names = ["Alpha.txt", "Beta.txt"]
        for name in names { try Data(name.utf8).write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let alpha = window.outlineRows.staticTexts["Alpha.txt"]
        let beta = window.outlineRows.staticTexts["Beta.txt"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 8))
        alpha.click()
        window.toolbars.buttons["toggleInspector"].click()
        link(app, to: "Beta.txt")
        beta.click()
        XCTAssertTrue(window.links["inspectorRelationOpen.relation.Reference"].waitForNonExistence(timeout: 5))
        link(app, to: "Alpha.txt", define: false)
        window.toolbars.buttons["toggleInspector"].click()
        openGraph(app)
        let summary = window.staticTexts["graphSummary"]
        let expandA = window.buttons["graphExpand.Alpha.txt"]
        let expandB = window.buttons["graphExpand.Beta.txt"]
        XCTAssertTrue(expandA.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertEqual(summary.value as? String, "2 个节点 · 2 条关联")
        captureWindow(window, named: "T217 同一对文件的两条有向边")
        expandA.click()
        XCTAssertTrue(expandB.waitForExistence(timeout: 5))
        XCTAssertEqual(summary.value as? String, "2 个节点 · 2 条关联")
        expandB.click()
        XCTAssertTrue(expandA.waitForExistence(timeout: 5))
        XCTAssertFalse(window.buttons["graphBack"].isEnabled)
        window.buttons["graphList"].click()
        let selected = window.outlineRows.containing(.staticText, identifier: "Beta.txt").firstMatch
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 5))

        alpha.click()
        XCTAssertFalse(selected.isSelected)
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Alpha")
        app.checkBoxes["fullSearchTraverse"].click()
        XCTAssertTrue(app.buttons["fullSearchResult.Alpha.txt"].waitForExistence(timeout: 8))
        app.menuButtons["searchViewMenu"].click()
        app.menuItems["关系图"].click()
        let reveal = app.buttons["graphReveal.Beta.txt"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 5), app.debugDescription)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "T217 搜索结果的局部关系图"
        shot.lifetime = .keepAlways
        add(shot)
        reveal.click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 5))
        for name in names {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(name.utf8))
        }
    }

    func testCollectionBacklinkAndUnavailableFile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let file = fixture.directory.appending(path: "Source.txt")
        try Data("origin".utf8).write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.staticTexts["Source.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let create = window.buttons["newCollection"]
        XCTAssertTrue(create.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        create.click()
        let field = app.textFields["collectionName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.typeText("Album")
        app.buttons["saveCollection"].click()
        XCTAssertTrue(window.buttons["collectionEditRule"].waitForExistence(timeout: 6))
        let rootID = Data(fixture.directory.path.utf8).base64EncodedString()
        window.buttons.matching(NSPredicate(format: "identifier == %@", "sidebar." + rootID)).firstMatch.click()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()
        window.toolbars.buttons["toggleInspector"].click()
        link(app, to: "Album")
        window.toolbars.buttons["toggleInspector"].click()
        openGraph(app)
        let album = window.buttons["graphReveal.Album"]
        XCTAssertTrue(album.waitForExistence(timeout: 6), window.debugDescription)
        album.click()
        XCTAssertTrue(window.buttons["collectionEditRule"].waitForExistence(timeout: 6))
        openGraph(app)
        let source = window.buttons["graphExpand.Source.txt"]
        XCTAssertTrue(source.waitForExistence(timeout: 6), window.debugDescription)
        captureWindow(window, named: "T217 空集合的反向引用")
        try FileManager.default.removeItem(at: file)
        window.buttons["graphRefresh"].click()
        XCTAssertTrue(window.staticTexts["暂无可见关联"].waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertFalse(source.exists)
        XCTAssertFalse(window.buttons["graphReveal.Source.txt"].exists)
        captureWindow(window, named: "T217 失效引用不保留名称或操作")
    }
}
