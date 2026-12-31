import AppKit
import XCTest

@MainActor
final class FavoriteViewsUITests: XCTestCase {
    private func row(_ name: String, at surface: String = "row", in window: XCUIElement) -> XCUIElement {
        window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                             "favorite.\(surface).", name)).firstMatch
    }

    private func saveView(_ name: String, in app: XCUIApplication, menu: String = "browserViewMenu") {
        app.menuButtons[menu].click()
        app.menuItems["另存视图…"].click()
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "视图名称")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.click()
        field.typeText(name)
        app.buttons["保存"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
    }

    func testOnlyToolbarAndQuickFavoritesHighlightOnHover() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Draft.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let artwork = window.outlineRows.staticTexts["Artwork"]
        XCTAssertTrue(artwork.waitForExistence(timeout: 8))
        window.menuButtons["favorite.add"].click()
        app.menuItems["收藏当前目录"].click()
        artwork.rightClick()
        app.menuItems["收藏"].click()
        for name in ["Fixture", "Artwork"] {
            let favorite = row(name, in: window)
            XCTAssertTrue(favorite.waitForExistence(timeout: 3))
            for action in ["显示在标题栏", "显示在快速收藏"] {
                favorite.rightClick()
                app.menuItems[action].click()
            }
        }

        // Sample the background above the label, away from icons and rounded corners.
        func brightness(_ item: XCUIElement) throws -> CGFloat {
            let image = try XCTUnwrap(NSBitmapImageRep(data: item.screenshot().pngRepresentation))
            let color = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 10)
            return try XCTUnwrap(color?.usingColorSpace(.sRGB)).brightnessComponent
        }

        func checkHover(at surface: String, highlights: Bool) throws {
            let current = row("Fixture", at: surface, in: window)
            let other = row("Artwork", at: surface, in: window)
            XCTAssertTrue(current.waitForExistence(timeout: 3))
            XCTAssertFalse(current.isSelected)
            XCTAssertEqual(current.value as? String ?? "", "")
            func hover(_ item: XCUIElement, from normal: CGFloat) throws {
                item.hover()
                let change = abs(try brightness(item) - normal)
                if highlights {
                    XCTAssertGreaterThan(change, 0.03, surface)
                } else {
                    XCTAssertLessThan(change, 0.02, surface)
                }
                XCTAssertFalse(item.isSelected)
            }
            let normal = try brightness(current)
            let otherNormal = try brightness(other)
            try hover(current, from: normal)
            try hover(other, from: otherNormal)
            XCTAssertEqual(try brightness(current), normal, accuracy: 0.02, surface)
        }

        artwork.hover()
        try checkHover(at: "row", highlights: false)
        try checkHover(at: "toolbar", highlights: true)
        let quick = row("Artwork", at: "floating", in: window)
        func openQuickFavorites() {
            window.toolbars.descendants(matching: .any)["viewOptions"].firstMatch.click()
            app.menuItems["快速收藏"].click()
            XCTAssertTrue(quick.waitForExistence(timeout: 3))
        }
        openQuickFavorites()
        let before = try brightness(quick)
        try checkHover(at: "floating", highlights: true)
        quick.click()
        XCTAssertTrue(window.outlineRows.staticTexts["Draft.txt"].waitForExistence(timeout: 4))
        XCTAssertFalse(quick.exists)
        openQuickFavorites()
        XCTAssertEqual(try brightness(quick), before, accuracy: 0.02)
        XCTAssertEqual(quick.value as? String ?? "", "")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(quick.waitForNonExistence(timeout: 3))
        row("Fixture", in: window).click()
        XCTAssertTrue(artwork.waitForExistence(timeout: 4))
    }

    func testGroupProjectionsReorderAndOpenCollection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Ready.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let ready = window.outlineRows.staticTexts["Ready.txt"]
        XCTAssertTrue(ready.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }
        let tab = window.buttons["newLocationTab"]
        let originalTop = tab.frame.minY - window.frame.minY
        let add = window.menuButtons["favorite.add"]
        add.click()
        app.menuItems["新建分组…"].click()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.click()
        field.typeText("Design")
        app.buttons["创建"].click()
        let group = row("Design", in: window)
        XCTAssertTrue(group.waitForExistence(timeout: 4))
        group.rightClick()
        app.menuItems["收藏当前目录"].click()
        let toolbar = row("Fixture", at: "toolbar", in: window)
        let quick = row("Fixture", at: "floating", in: window)
        XCTAssertTrue(row("Fixture", in: window).waitForExistence(timeout: 3))
        XCTAssertFalse(toolbar.exists)
        XCTAssertFalse(quick.exists)
        window.buttons["newCollection"].click()
        let name = app.textFields["collectionName"]
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        name.typeText("Album")
        app.buttons["saveCollection"].click()
        let rule = window.buttons["collectionEditRule"]
        XCTAssertTrue(rule.waitForExistence(timeout: 5))
        group.rightClick()
        app.menuItems["收藏当前集合"].click()
        let album = row("Album", in: window)
        XCTAssertTrue(album.waitForExistence(timeout: 4))
        captureWindow(window, named: "T254 默认仅侧栏显示分组")
        for action in ["显示在标题栏", "显示在快速收藏"] {
            group.rightClick()
            app.menuItems[action].click()
        }
        XCTAssertTrue(toolbar.waitForExistence(timeout: 4), window.debugDescription)
        let toolbarAlbum = row("Album", at: "toolbar", in: window)
        let bar = window.toolbars.firstMatch
        let first = row("Design", at: "toolbar", in: bar)
        captureWindow(window, named: "书签宽窗")
        XCTAssertTrue(first.isHittable, bar.debugDescription)
        XCTAssertEqual(tab.frame.minY - window.frame.minY, originalTop, accuracy: 1)
        XCTAssertGreaterThan(first.frame.minX, add.frame.maxX)
        XCTAssertLessThan(first.frame.maxX, toolbar.frame.minX + 1)
        XCTAssertLessThan(toolbar.frame.midX, toolbarAlbum.frame.midX)
        XCTAssertEqual(toolbar.frame.midY, bar.frame.midY, accuracy: 1)
        XCTAssertLessThanOrEqual(toolbarAlbum.frame.maxX, window.workspaceSwitcher.frame.minX)
        resizeWindow(window, toWidth: 520)
        captureWindow(window, named: "书签窄窗")
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 3))
        XCTAssertTrue(window.workspaceSwitcher.isHittable)
        let overflow = bar.menuButtons["favorite.overflow"]
        XCTAssertTrue(overflow.isHittable, bar.debugDescription)
        overflow.click()
        XCTAssertTrue(app.menuItems["Album"].exists)
        app.typeKey(.escape, modifierFlags: [])
        resizeWindow(window, toWidth: 900)
        XCTAssertTrue(toolbarAlbum.wait(for: \.isHittable, toEqual: true, timeout: 4))
        toolbarAlbum.rightClick()
        app.menuItems["上移"].click()
        XCTAssertLessThan(album.frame.midY, row("Fixture", in: window).frame.midY)
        XCTAssertLessThan(toolbarAlbum.frame.midX, toolbar.frame.midX)
        toolbar.click()
        XCTAssertTrue(ready.waitForExistence(timeout: 5), window.debugDescription)
        window.toolbars.descendants(matching: .any)["viewOptions"].firstMatch.click()
        app.menuItems["快速收藏"].click()
        XCTAssertTrue(quick.waitForExistence(timeout: 3), window.debugDescription)
        let quickAlbum = row("Album", at: "floating", in: window)
        XCTAssertLessThan(quickAlbum.frame.midY, quick.frame.midY)
        captureWindow(window, named: "标题栏重排后侧栏与快速收藏同步")
        quickAlbum.click()
        XCTAssertTrue(rule.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(quick.exists)
        XCTAssertFalse(album.isSelected)
        XCTAssertEqual(album.value as? String ?? "", "")
    }

    func testDirectoryViewRestoresFilterAndRejectsSameNameReplacement() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for file in ["Notes.txt", "Report.txt"] {
            try Data().write(to: fixture.directory.appending(path: file))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.txt"]
        let report = window.outlineRows.staticTexts["Report.txt"]
        XCTAssertTrue(notes.waitForExistence(timeout: 8))
        saveView("All", in: app)
        notes.click()
        app.typeText("Report")
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        saveView("Reports", in: app)
        window.menuButtons["favorite.add"].click()
        app.menuItems["收藏当前命名视图"].click()
        let favorite = row("Reports", in: window)
        XCTAssertTrue(favorite.waitForExistence(timeout: 3))
        window.buttons["namedViewTab.All"].click()
        XCTAssertTrue(notes.waitForExistence(timeout: 4))
        favorite.click()
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        XCTAssertTrue(report.exists)
        XCTAssertFalse(favorite.isSelected)
        XCTAssertEqual(favorite.value as? String ?? "", "")
        captureWindow(window, named: "T254 收藏恢复目录命名视图的筛选")
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["删除视图…"].click()
        app.buttons["删除"].click()
        XCTAssertTrue(notes.waitForExistence(timeout: 4))
        saveView("Reports", in: app)
        favorite.click()
        XCTAssertTrue(app.buttons["好"].waitForExistence(timeout: 4))
        app.buttons["好"].click()
        XCTAssertEqual(favorite.value as? String, "已失效")
        XCTAssertTrue(notes.exists)
    }

    func testSearchFavoritesRestoreFilterAndRejectRemovedSearch() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for file in ["Report.txt", "Report.md"] {
            try Data().write(to: fixture.directory.appending(path: file))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let plain = window.outlineRows.staticTexts["Report.txt"]
        XCTAssertTrue(plain.waitForExistence(timeout: 8))
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Report")
        app.checkBoxes["fullSearchTraverse"].click()
        let markdown = app.buttons["fullSearchResult.Report.md"]
        XCTAssertTrue(markdown.waitForExistence(timeout: 8))
        app.menuButtons["savedSearchMenu"].click()
        app.menuItems["保存搜索位置…"].click()
        app.buttons["保存"].click()
        let filter = app.textFields["searchViewFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 4))
        filter.click()
        filter.typeText("txt")
        saveView("Text", in: app, menu: "searchViewMenu")
        app.buttons["closeFullSearch"].click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 4))
        for title in ["Report", "Report · Text"] {
            window.menuButtons["favorite.add"].click()
            app.menuItems["收藏已存搜索"].hover()
            let command = app.menuItems[title]
            XCTAssertTrue(command.waitForExistence(timeout: 3), app.debugDescription)
            command.click()
        }
        let favorite = row("Text", in: window)
        favorite.click()
        XCTAssertTrue(app.buttons["fullSearchResult.Report.txt"].waitForExistence(timeout: 8))
        XCTAssertEqual(query.value as? String, "Report")
        XCTAssertEqual(filter.value as? String, "txt")
        XCTAssertFalse(markdown.exists)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "T254 收藏打开已存搜索的命名视图"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["closeFullSearch"].click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 4))
        row("Report", in: window).click()
        XCTAssertTrue(markdown.waitForExistence(timeout: 8))
        app.menuButtons["savedSearchMenu"].click()
        app.menuItems["移除此搜索位置…"].click()
        app.buttons["移除"].click()
        XCTAssertTrue(filter.waitForNonExistence(timeout: 4))
        app.buttons["closeFullSearch"].click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 4))
        favorite.click()
        XCTAssertTrue(app.buttons["好"].waitForExistence(timeout: 4), app.debugDescription)
        app.buttons["好"].click()
        XCTAssertEqual(favorite.value as? String, "已失效")
        XCTAssertTrue(plain.exists)
        XCTAssertFalse(query.exists)
        captureWindow(window, named: "T254 已删除搜索的收藏不跳转")
    }
}
