import XCTest

@MainActor
final class SidebarTreeUITests: XCTestCase {
    func testLocationTabsKeepSidebarAndRetargetFiles() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Projects")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Draft.txt"))
        try Data().write(to: fixture.directory.appending(path: "Root.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let files = window.outlineRows.staticTexts
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        let tree = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.tree.'"))
        XCTAssertTrue(files["Projects"].waitForExistence(timeout: 8))
        files["Projects"].doubleClick()
        let start = window.buttons["个人目录"]
        let collection = window.buttons["sidebar.section.collections"]
        func check(_ file: String, selected: String) {
            XCTAssertTrue(files[file].waitForExistence(timeout: 5))
            XCTAssertTrue(tree[selected].waitForExistence(timeout: 5))
            XCTAssertEqual(tree[selected].value as? String, "已选中")
            XCTAssertTrue(tree["Projects"].exists)
            XCTAssertTrue(start.exists)
            XCTAssertTrue(collection.exists)
        }
        check("Draft.txt", selected: "Projects")
        let first = tabs.element(boundBy: 0).identifier
        window.buttons["newLocationTab"].click()
        check("Root.txt", selected: "Fixture")
        window.buttons[first].click()
        check("Draft.txt", selected: "Projects")
        let close = first.replacingOccurrences(of: "locationTab.", with: "locationTab.close.")
        window.buttons[close].click()
        check("Root.txt", selected: "Fixture")
        XCTAssertEqual(tabs.count, 1)
    }

    func testHiddenDirectoriesFollowActivePaneAndRestoreExpandedBranches() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for path in ["Projects/Album", ".Hidden/Inside", "Flagged"] {
            try FileManager.default.createDirectory(at: fixture.directory.appending(path: path),
                                                    withIntermediateDirectories: true)
        }
        var flagged = fixture.directory.appending(path: "Flagged")
        var values = URLResourceValues()
        values.isHidden = true
        try flagged.setResourceValues(values)
        try Data().write(to: fixture.directory.appending(path: "Root.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let files = window.outlineRows.staticTexts
        let rows = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.tree.'"))
        XCTAssertTrue(files["Projects"].waitForExistence(timeout: 8))
        files["Projects"].doubleClick()
        XCTAssertTrue(rows["Projects"].waitForExistence(timeout: 5))
        XCTAssertFalse(rows[".Hidden"].exists)
        XCTAssertFalse(rows["Flagged"].exists)
        window.buttons["展开Projects"].click()
        XCTAssertTrue(rows["Album"].waitForExistence(timeout: 5))

        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(files["Root.txt"].waitForExistence(timeout: 5))
        files["Root.txt"].click()
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(files[".Hidden"].waitForExistence(timeout: 5))
        XCTAssertTrue(rows[".Hidden"].waitForExistence(timeout: 5))
        XCTAssertTrue(rows["Flagged"].exists)
        window.buttons["展开.Hidden"].click()
        XCTAssertTrue(rows["Inside"].waitForExistence(timeout: 5))

        files["Album"].click()
        XCTAssertTrue(rows[".Hidden"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(rows["Album"].waitForExistence(timeout: 5))
        XCTAssertFalse(rows["Flagged"].exists)
        XCTAssertFalse(rows["Inside"].exists)
        files["Root.txt"].click()
        XCTAssertTrue(rows["Inside"].waitForExistence(timeout: 5))
        XCTAssertTrue(rows["Album"].waitForExistence(timeout: 5))
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(files[".Hidden"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(rows[".Hidden"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(rows["Album"].waitForExistence(timeout: 5))
        XCTAssertFalse(rows["Flagged"].exists)
    }

    func testLiveTreeFollowsOnlyTheActivePaneAndRetainsExpandedBranches() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let deep = fixture.directory.appending(path: "Projects/Album")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data().write(to: deep.appending(path: "Draft.txt"))
        try Data().write(to: fixture.directory.appending(path: "Root.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let files = window.outlineRows.staticTexts
        let projects = files["Projects"]
        XCTAssertTrue(projects.waitForExistence(timeout: 8))
        projects.doubleClick()
        XCTAssertTrue(files["Album"].waitForExistence(timeout: 5))
        files["Album"].doubleClick()
        let draft = files["Draft.txt"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let rows = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.tree.'"))
        let album = rows["Album"]
        XCTAssertTrue(album.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(album.value as? String, "已选中")
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(files["Root.txt"].waitForExistence(timeout: 5))
        files["Root.txt"].click()
        XCTAssertEqual(window.buttons.matching(identifier: "sidebar.section.tree").count, 1)
        XCTAssertEqual(rows["Fixture"].value as? String, "已选中")
        XCTAssertNotEqual(album.value as? String, "已选中")
        captureWindow(window, named: "T081 右栏起始目录，左栏展开分支保留")
        draft.click()
        XCTAssertEqual(album.value as? String, "已选中")
        XCTAssertNotEqual(rows["Fixture"].value as? String, "已选中")
        XCTAssertEqual(rows.count, 4)
        captureWindow(window, named: "T081 切回左栏定位画册")
    }

    func testIndependentSelectionDisclosureLockFilterAndLocateDoNotNavigate() {
        continueAfterFailure = false
        let app = launchFolio(location: "cover")
        let window = app.windows.firstMatch
        let buttons = window.buttons
        let cover = buttons["sidebar.cover"]
        let album = buttons["sidebar.album"]
        let draft = window.outlineRows.staticTexts["封面草稿.pdf"]
        let header = buttons["sidebar.section.tree"]
        let locate = buttons["tree.locate"]
        let options = window.descendants(matching: .any)["tree.options"]
        func choose(_ title: String) {
            options.click()
            let item = app.menuItems[title]
            XCTAssertTrue(item.waitForExistence(timeout: 3), app.debugDescription)
            item.click()
        }
        XCTAssertTrue(cover.waitForExistence(timeout: 5))
        XCTAssertTrue(options.isHittable)
        XCTAssertEqual(options.frame.midY, header.frame.midY, accuracy: 3)
        XCTAssertEqual(locate.frame.midY, header.frame.midY, accuracy: 3)
        choose("独立浏览")
        buttons["tree.expand.album"].click()
        XCTAssertTrue(cover.waitForNonExistence(timeout: 3))
        buttons["tree.expand.album"].click()
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        album.click()
        XCTAssertEqual(album.value as? String, "已选中")
        XCTAssertTrue(draft.exists)
        choose("锁定为根")
        XCTAssertTrue(buttons["sidebar.projects"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(draft.exists)
        captureWindow(window, named: "T081 独立浏览锁定画册，文件栏仍显示封面")
        choose("过滤目录")
        let filter = window.textFields["tree.filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 3))
        filter.click()
        filter.typeText("missing")
        XCTAssertTrue(window.staticTexts["没有匹配的目录"].waitForExistence(timeout: 3))
        XCTAssertFalse(cover.exists)
        XCTAssertTrue(draft.exists)
        locate.click()
        XCTAssertTrue(filter.waitForNonExistence(timeout: 3))
        XCTAssertTrue(cover.waitForExistence(timeout: 3))
        XCTAssertEqual(cover.value as? String, "已选中")
        XCTAssertTrue(draft.exists)
        choose("过滤目录")
        buttons["tree.clearFilter"].click()
        XCTAssertTrue(filter.waitForNonExistence(timeout: 3))
        XCTAssertFalse(buttons["sidebar.projects"].exists)
        choose("解除根锁定")
        XCTAssertTrue(buttons["sidebar.projects"].waitForExistence(timeout: 3))
        buttons["sidebar.pages"].click()
        XCTAssertTrue(draft.exists)
        choose("跟随活跃面板")
        XCTAssertEqual(cover.value as? String, "已选中")
        XCTAssertTrue(draft.exists)
        captureWindow(window, named: "T081 解除锁定并恢复跟随文件栏")
    }
}
