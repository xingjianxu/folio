import XCTest

@MainActor
final class SidebarFavoritesUITests: XCTestCase {
    private func drag(_ source: XCUIElement, to target: XCUIElement) {
        let center = CGVector(dx: 0.5, dy: 0.5)
        source.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.3, thenDragTo: target.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.4
        )
    }

    func testFavoriteTabRowsAndKeyboardShortcuts() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Draft.txt"))
        try Data().write(to: folder.appending(path: "Second.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let favorites = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorite.row.'"))
        let bookmarks = window.toolbars.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorite.toolbar.'"))
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        let artwork = rows.staticTexts["Artwork"]
        XCTAssertTrue(artwork.waitForExistence(timeout: 8))
        let original = tabs.firstMatch.identifier
        artwork.rightClick()
        window.menuItems["在新标签页中打开"].click()
        let draft = rows.containing(.staticText, identifier: "Draft.txt").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        window.buttons[original].rightClick()
        app.menuItems["收藏"].firstMatch.click()
        XCTAssertTrue(favorites["Fixture"].waitForExistence(timeout: 4))
        XCTAssertTrue(bookmarks["Fixture"].waitForExistence(timeout: 4))
        XCTAssertTrue(draft.exists)
        draft.click()
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertFalse(draft.isSelected)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Artwork"].waitForExistence(timeout: 4))
        XCTAssertTrue(bookmarks["Artwork"].waitForExistence(timeout: 4))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Artwork"].waitForNonExistence(timeout: 4))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Artwork"].waitForExistence(timeout: 4))

        draft.click()
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Draft.txt"].waitForExistence(timeout: 4))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Draft.txt"].waitForNonExistence(timeout: 4))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Draft.txt"].waitForExistence(timeout: 4))

        let second = rows.containing(.staticText, identifier: "Second.txt").firstMatch
        second.rightClick()
        window.menuItems["收藏"].click()
        XCTAssertTrue(favorites["Second.txt"].waitForExistence(timeout: 4))
        XCTAssertTrue(draft.isSelected)
        second.rightClick()
        window.menuItems["取消收藏"].click()
        XCTAssertTrue(favorites["Second.txt"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(draft.isSelected)

        XCUIElement.perform(withKeyModifiers: .command) { second.click() }
        XCTAssertTrue(draft.isSelected && second.isSelected)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Draft.txt"].exists && favorites["Artwork"].exists)
        XCTAssertFalse(favorites["Second.txt"].exists)

        favorites["Fixture"].click()
        XCTAssertTrue(artwork.waitForExistence(timeout: 4))
        artwork.click()
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Artwork"].waitForNonExistence(timeout: 4))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(favorites["Artwork"].waitForExistence(timeout: 4))
        favorites["Draft.txt"].click()
        XCTAssertTrue(draft.waitForExistence(timeout: 4))
        XCTAssertTrue(draft.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertEqual(favorites.count, 3)
        XCTAssertEqual(bookmarks.count, 3)
    }

    func testLegacyCommandShowsUnsupportedWithoutChangingFavorites() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let id = UUID().uuidString
        let entry: [String: Any] = [
            "id": id, "name": "旧命令", "target": ["command": ["_0": "legacy-command"]],
            "placements": ["sidebar", "toolbar"], "isUnavailable": true
        ]
        let url = fixture.data.appending(path: "favorites.json")
        let saved = try JSONSerialization.data(withJSONObject: ["version": 1, "entries": [entry]])
        try saved.write(to: url)

        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.buttons["favorite.row." + id]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertEqual(row.value as? String, "不支持")
        XCTAssertEqual(window.toolbars.buttons["favorite.toolbar." + id].value as? String, "不支持")
        row.click()
        XCTAssertTrue(app.staticTexts["当前版本不支持打开此类旧版收藏。可以保留或移除此收藏。"].waitForExistence(timeout: 5))
        app.buttons["好"].click()
        XCTAssertEqual(try Data(contentsOf: url), saved)
    }

    func testDropRelaunchNavigateAndRetryDeniedDirectory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Artwork")
        let file = folder.appending(path: "Draft.txt")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: file)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let source = window.outlineRows.staticTexts["Artwork"]
        let header = window.buttons["sidebar.section.favorites"]
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        let rows = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorite.row.'"))
        drag(source, to: header)
        let favorite = rows["Artwork"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 5), window.debugDescription)
        let originalID = favorite.identifier
        let bookmark = window.toolbars.buttons[originalID.replacingOccurrences(of: "favorite.row.", with: "favorite.toolbar.")]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 3))
        drag(source, to: header)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: fixture.directory.path), ["Artwork"])
        captureWindow(window, named: "T084 重复拖入仅保留一个引用")
        app.terminate()
        app.launch()
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        XCTAssertTrue(favorite.waitForExistence(timeout: 3))
        XCTAssertEqual(favorite.identifier, originalID)
        XCTAssertTrue(bookmark.waitForExistence(timeout: 3))
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        favorite.click()
        let dismiss = app.buttons["好"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "T084 无权访问时提示失效")
        dismiss.click()
        XCTAssertTrue(source.exists)
        XCTAssertEqual(favorite.value as? String, "已失效")
        XCTAssertEqual(bookmark.value as? String, "已失效")
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        favorite.click()
        let draft = window.outlineRows.staticTexts["Draft.txt"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(favorite.isSelected)
        XCTAssertEqual(favorite.value as? String ?? "", "")
        captureWindow(window, named: "T084 重启并恢复权限后一键打开目录")
        bookmark.rightClick()
        app.menuItems["从收藏夹移除"].click()
        XCTAssertTrue(favorite.waitForNonExistence(timeout: 3))
        XCTAssertTrue(bookmark.waitForNonExistence(timeout: 3))
        XCTAssertTrue(draft.exists)
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
    }

    func testAddGroupAndDragToReorderWithoutSeparators() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Ready.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Ready.txt"].waitForExistence(timeout: 8))
        let add = window.menuButtons["favorite.add"]
        let rows = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorite.row.'"))
        add.click()
        app.menuItems["收藏当前目录"].click()
        let folder = rows["Fixture"]
        XCTAssertTrue(folder.waitForExistence(timeout: 3))
        add.click()
        XCTAssertFalse(app.menuItems["添加分隔线"].exists)
        app.menuItems["新建分组…"].click()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.click()
        field.typeText("Design")
        app.buttons["创建"].click()
        let group = rows["Design"]
        XCTAssertTrue(group.waitForExistence(timeout: 3), window.debugDescription)
        group.rightClick()
        XCTAssertFalse(app.menuItems["添加分隔线"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertGreaterThan(group.frame.midY, folder.frame.midY)
        drag(group, to: folder)
        XCTAssertTrue(rows.element(boundBy: 0).wait(for: \.identifier, toEqual: group.identifier, timeout: 3))
        drag(folder, to: group)
        XCTAssertGreaterThan(folder.frame.midY, group.frame.midY)
        group.click()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 3))
        group.click()
        XCTAssertTrue(folder.waitForExistence(timeout: 3))
        captureWindow(window, named: "收藏重排与分组")
    }
}
