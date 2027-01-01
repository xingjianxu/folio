import XCTest

@MainActor
final class FileOutlineUITests: XCTestCase {
    private func open(_ fixture: LiveBrowserFixture) throws -> XCUIApplication {
        continueAfterFailure = false
        for path in ["Design/Photos", "Archive", "Output"] {
            try FileManager.default.createDirectory(at: fixture.directory.appending(path: path),
                                                    withIntermediateDirectories: true)
        }
        for name in ["Design/Photos/leaf.txt", "Design/draft.txt", "Archive/old.txt", "root.txt"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        XCTAssertTrue(app.windows.firstMatch.outlineRows.staticTexts["Design"].waitForExistence(timeout: 8))
        return app
    }

    func testDisclosureKeepsOtherSelectionsAndDoubleClickNavigates() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let root = rows.staticTexts["root.txt"]
        let draft = rows.staticTexts["draft.txt"]
        let design = rows.staticTexts["Design"]
        let disclosure = rows.descendants(matching: .any)["fileDisclosure.Design"].firstMatch
        let nested = rows.descendants(matching: .any)["fileDisclosure.Photos"].firstMatch
        func selected(_ name: String) -> Bool {
            rows.containing(.staticText, identifier: name).firstMatch.isSelected
        }
        root.click()
        XCTAssertTrue(disclosure.waitForExistence(timeout: 4), window.debugDescription)
        // The icon starts after the gap and the label's leading padding.
        let nameHeader = window.fileHeader("名称")
        let left = rows.containing(.staticText, identifier: "Design").firstMatch.frame.minX
        XCTAssertEqual(disclosure.frame.midX - left, 18, accuracy: 0.5)
        XCTAssertEqual(nameHeader.frame.minX, left, accuracy: 0.5)
        XCTAssertEqual(nameHeader.frame.minX + 31, disclosure.frame.maxX + 6, accuracy: 1)
        XCTAssertEqual(design.frame.minX, root.frame.minX, accuracy: 1)
        // A click near the moved button's right edge still expands the folder.
        disclosure.coordinate(withNormalizedOffset: .init(dx: 0.875, dy: 0.5)).click()
        XCTAssertTrue(draft.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(selected("root.txt"))
        XCTAssertFalse(selected("Design"))
        XCTAssertEqual(draft.frame.minX - design.frame.minX, 15, accuracy: 1)
        nested.click()
        let leaf = rows.staticTexts["leaf.txt"]
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(leaf.frame.minX, draft.frame.minX)
        XCUIElement.perform(withKeyModifiers: .shift) { leaf.click() }
        XCTAssertTrue(selected("leaf.txt"))
        XCTAssertTrue(selected("root.txt"))
        // Folders sort before files, so draft.txt follows the Photos subtree.
        XCTAssertTrue(selected("draft.txt"), "draft.txt should follow Photos")
        XCTAssertEqual(selected("Output"), rows.staticTexts["Output"].frame.midY > leaf.frame.midY)
        root.click()
        XCUIElement.perform(withKeyModifiers: .command) { leaf.click() }
        XCTAssertTrue(selected("leaf.txt"))
        XCTAssertTrue(selected("root.txt"))
        disclosure.click()
        XCTAssertTrue(leaf.waitForNonExistence(timeout: 4))
        XCTAssertTrue(selected("root.txt"))
        XCTAssertFalse(selected("Design"))
        XCTAssertTrue((window.staticTexts["browserSummary"].value as? String)?.contains(" · 已选 1 项目") == true)
        design.doubleClick()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertFalse(root.exists)
    }

    func testOrdinaryCollapseRestoresBranchesButOptionCollapseForgetsThem() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let design = rows.descendants(matching: .any)["fileDisclosure.Design"].firstMatch
        let photos = rows.descendants(matching: .any)["fileDisclosure.Photos"].firstMatch
        let leaf = rows.staticTexts["leaf.txt"]
        let root = rows.containing(.staticText, identifier: "root.txt").firstMatch
        design.click()
        XCTAssertTrue(photos.waitForExistence(timeout: 5))
        photos.click()
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        rows.staticTexts["root.txt"].click()
        for recursive in [false, true] {
            XCUIElement.perform(withKeyModifiers: .command) { leaf.click() }
            XCTAssertTrue(root.isSelected)
            XCTAssertTrue(rows.containing(.staticText, identifier: "leaf.txt").firstMatch.isSelected)
            if recursive {
                XCUIElement.perform(withKeyModifiers: .option) { design.click() }
            } else {
                design.click()
            }
            XCTAssertTrue(photos.waitForNonExistence(timeout: 5))
            XCTAssertFalse(leaf.exists)
            XCTAssertTrue(root.isSelected)
            XCTAssertTrue((window.staticTexts["browserSummary"].value as? String)?.hasPrefix("共 4 项 · 已选 1 项目") == true)
            design.click()
            XCTAssertTrue(photos.waitForExistence(timeout: 5))
            if recursive {
                XCTAssertFalse(leaf.waitForExistence(timeout: 1))
                XCTAssertTrue((window.staticTexts["browserSummary"].value as? String)?.hasPrefix("共 6 项 · 已选 1 项目") == true)
            } else {
                XCTAssertTrue(leaf.waitForExistence(timeout: 5))
                XCTAssertFalse(rows.containing(.staticText, identifier: "leaf.txt").firstMatch.isSelected)
            }
            XCTAssertTrue(root.isSelected)
        }
    }

    func testArrowsAndOptionTraverseAndCollapseSubtree() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let design = rows.staticTexts["Design"]
        let photos = rows.staticTexts["Photos"]
        let leaf = rows.staticTexts["leaf.txt"]
        design.click()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(photos.waitForExistence(timeout: 4), window.debugDescription)
        XCTAssertFalse(leaf.exists)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(rows.containing(.staticText, identifier: "Photos").firstMatch.isSelected, "Down selects Photos")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(rows.containing(.staticText, identifier: "Design").firstMatch.isSelected)
        app.typeKey(.rightArrow, modifierFlags: .option)
        XCTAssertTrue(leaf.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(rows.staticTexts["old.txt"].exists)
        // Option-left also clears remembered descendants after an ordinary collapse.
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(photos.waitForNonExistence(timeout: 5))
        app.typeKey(.leftArrow, modifierFlags: .option)
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(photos.waitForExistence(timeout: 4))
        XCTAssertFalse(leaf.waitForExistence(timeout: 1))
        app.typeKey(.rightArrow, modifierFlags: .option)
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        app.typeKey(.leftArrow, modifierFlags: .option)
        XCTAssertTrue(photos.waitForNonExistence(timeout: 5))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(photos.waitForExistence(timeout: 4))
        XCTAssertFalse(leaf.exists)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(photos.waitForNonExistence(timeout: 4))
        let disclosure = rows.descendants(matching: .any)["fileDisclosure.Design"].firstMatch
        XCUIElement.perform(withKeyModifiers: .option) { disclosure.click() }
        XCTAssertTrue(leaf.waitForExistence(timeout: 5))
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(rows.containing(.staticText, identifier: "leaf.txt").firstMatch.isSelected)
        XCTAssertTrue((window.staticTexts["browserSummary"].value as? String)?.hasPrefix("共 7 项 · 已选 7 项目") == true,
                      window.debugDescription)
        // Command-click opens a directory in a new tab. Invert a single
        // selection to exclude just the parent while keeping its descendants.
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        let original = tabs.firstMatch.identifier
        design.click()
        XCTAssertEqual(rows.matching(NSPredicate(format: "selected == YES")).count, 1)
        app.menuBars.menuBarItems["浏览"].click()
        app.menuBars.menuItems["反选"].click()
        XCTAssertTrue((window.staticTexts["browserSummary"].value as? String)?.hasPrefix("共 7 项 · 已选 6 项目") == true)
        XCTAssertTrue(rows.containing(.staticText, identifier: "leaf.txt").firstMatch.isSelected)
        XCTAssertFalse(rows.containing(.staticText, identifier: "Design").firstMatch.isSelected)
        XCUIElement.perform(withKeyModifiers: .option) { disclosure.click() }
        XCTAssertTrue(photos.waitForNonExistence(timeout: 4))
        XCTAssertTrue((window.staticTexts["browserSummary"].value as? String)?.hasPrefix("共 4 项 · 已选 3 项目") == true)
        XCTAssertEqual(tabs.count, 1)
        XCTAssertEqual(tabs.firstMatch.identifier, original)
    }

    func testDragTwoNestedFilesToExpandedFolder() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        for name in ["Design", "Archive", "Output"] {
            rows.descendants(matching: .any)["fileDisclosure." + name].firstMatch.click()
        }
        let draft = rows.staticTexts["draft.txt"]
        let old = rows.staticTexts["old.txt"]
        XCTAssertTrue(draft.waitForExistence(timeout: 4))
        XCTAssertTrue(old.waitForExistence(timeout: 4))
        draft.click()
        XCUIElement.perform(withKeyModifiers: .command) { old.click() }
        let center = CGVector(dx: 0.5, dy: 0.5)
        XCUIElement.perform(withKeyModifiers: .option) {
            old.coordinate(withNormalizedOffset: center).click(
                forDuration: 0.2, thenDragTo: rows.staticTexts["Output"].coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.3
            )
        }
        for name in ["Archive/old.txt", "Design/draft.txt"] {
            let input = fixture.directory.appending(path: name)
            let output = fixture.directory.appending(path: "Output").appending(path: input.lastPathComponent)
            expectation(for: NSPredicate { _, _ in FileManager.default.fileExists(atPath: output.path) },
                        evaluatedWith: app)
            waitForExpectations(timeout: 8)
            XCTAssertEqual(try Data(contentsOf: output), Data(name.utf8))
            XCTAssertEqual(try Data(contentsOf: input), Data(name.utf8))
        }
    }

    func testSamePathTabsKeepIndependentBranchesAndSelection() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let draft = rows.staticTexts["draft.txt"].firstMatch
        let old = rows.staticTexts["old.txt"].firstMatch
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        rows.descendants(matching: .any)["fileDisclosure.Design"].firstMatch.click()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        draft.click()
        window.buttons["newLocationTab"].firstMatch.click()
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        let archive = rows.descendants(matching: .any)["fileDisclosure.Archive"].firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.click()
        XCTAssertTrue(old.waitForExistence(timeout: 5))
        old.click()
        XCTAssertEqual(tabs.count, 2)
        tabs.element(boundBy: 0).click()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.containing(.staticText, identifier: "draft.txt").firstMatch.isSelected)
        XCTAssertFalse(old.exists)
        tabs.element(boundBy: 1).click()
        XCTAssertTrue(old.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.containing(.staticText, identifier: "old.txt").firstMatch.isSelected)
        XCTAssertFalse(draft.exists)
    }

    func testRemovedLastBranchInvalidatesWholeDeduplicatedBatch() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        rows.descendants(matching: .any)["fileDisclosure.Design"].firstMatch.click()
        let draft = rows.staticTexts["draft.txt"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        rows.staticTexts["Design"].click()
        XCUIElement.perform(withKeyModifiers: .command) {
            draft.click()
            rows.staticTexts["root.txt"].click()
        }
        XCTAssertTrue((window.staticTexts["browserSummary"].value as? String)?.contains(" · 已选 3 项目") == true)
        app.typeKey(.delete, modifierFlags: .command)
        let confirm = app.buttons["confirmDelete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["移入废纸篓 · 2 项，可恢复"].exists ||
                      app.staticTexts["永久删除 · 2 项，无法恢复"].exists)
        // Move the only expanded branch out of this listing while the sheet
        // is open. The untouched root file must not become a separate job.
        let moved = fixture.directory.appending(path: "Archive/Moved")
        try FileManager.default.moveItem(at: fixture.directory.appending(path: "Design"), to: moved)
        XCTAssertTrue(app.staticTexts["deleteError"].waitForExistence(timeout: 8))
        XCTAssertFalse(confirm.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        XCTAssertTrue(window.staticTexts["所选项目已更改，请刷新后重新选择。"].waitForExistence(timeout: 5))
        app.typeKey(.delete, modifierFlags: .command)
        XCTAssertFalse(confirm.waitForExistence(timeout: 2))
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "root.txt")), Data("root.txt".utf8))
        XCTAssertEqual(try Data(contentsOf: moved.appending(path: "draft.txt")), Data("Design/draft.txt".utf8))
    }

    func testSplitPaneCopiesAcrossBranchesAndKeepsPath() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        rows.staticTexts["Output"].doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(rows.staticTexts["Design"].waitForExistence(timeout: 5))
        for name in ["Design", "Archive"] {
            rows.descendants(matching: .any)["fileDisclosure." + name].firstMatch.click()
        }
        let draft = rows.staticTexts["draft.txt"].firstMatch
        let old = rows.staticTexts["old.txt"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertTrue(old.waitForExistence(timeout: 5))
        draft.click()
        XCUIElement.perform(withKeyModifiers: .command) { old.click() }
        XCTAssertTrue(rows.staticTexts["root.txt"].exists)
        XCTAssertTrue(window.staticTexts["此文件夹为空"].exists)
        app.typeKey("c", modifierFlags: [.control, .shift, .command])
        let confirm = app.buttons["confirmTransfer"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), window.debugDescription)
        let output = fixture.directory.appending(path: "Output")
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, output.path)
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 6))
        for name in ["Archive/old.txt", "Design/draft.txt"] {
            let input = fixture.directory.appending(path: name)
            let copy = output.appending(path: input.lastPathComponent)
            expectation(for: NSPredicate { _, _ in FileManager.default.fileExists(atPath: copy.path) },
                        evaluatedWith: app)
            waitForExpectations(timeout: 8)
            XCTAssertEqual(try Data(contentsOf: copy), Data(name.utf8))
            XCTAssertEqual(try Data(contentsOf: input), Data(name.utf8))
        }
    }

    func testNestedPagesSelectOffscreenRowsAndRetainExclusions() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Pages")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for index in 0...800 {
            try Data().write(to: folder.appending(path: "page-\(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let pages = rows.staticTexts["Pages"]
        XCTAssertTrue(pages.waitForExistence(timeout: 8))
        pages.click()
        app.typeKey(.rightArrow, modifierFlags: [])
        let first = rows.staticTexts["page-0.txt"].firstMatch
        let last = rows.staticTexts["page-800.txt"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 7))
        app.typeKey("a", modifierFlags: .command)
        let summary = window.staticTexts["browserSummary"]
        // The menu command resolves any missing pages before it changes selection.
        let selected = window.staticTexts.matching(NSPredicate(
            format: "identifier == 'browserSummary' AND value BEGINSWITH '共 802 项 · 已选 802 项目'"
        )).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 8), String(describing: summary.value))
        // Command-click on a folder opens it in a new tab. Exclude two files.
        XCUIElement.perform(withKeyModifiers: .command) {
            rows.staticTexts["page-1.txt"].firstMatch.click()
            first.click()
        }
        XCTAssertTrue((summary.value as? String)?.hasPrefix("共 802 项 · 已选 800 项目") == true,
                      String(describing: summary.value))
        app.typeKey(.end, modifierFlags: [])
        XCTAssertTrue(last.waitForExistence(timeout: 7))
        XCTAssertTrue(rows.containing(.staticText, identifier: "page-800.txt").firstMatch.isSelected)
        window.buttons["newLocationTab"].firstMatch.click()
        XCTAssertTrue(last.waitForNonExistence(timeout: 5))
        window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        )).element(boundBy: 0).click()
        XCTAssertTrue(last.waitForExistence(timeout: 7))
        XCTAssertTrue(window.frame.contains(last.frame))
        XCTAssertTrue(rows.containing(.staticText, identifier: "page-800.txt").firstMatch.isSelected)
        app.typeKey(.home, modifierFlags: [])
        XCTAssertTrue(first.waitForExistence(timeout: 7))
        XCTAssertFalse(rows.containing(.staticText, identifier: "page-0.txt").firstMatch.isSelected)
        XCTAssertFalse(rows.containing(.staticText, identifier: "page-1.txt").firstMatch.isSelected)
        XCTAssertTrue(rows.containing(.staticText, identifier: "Pages").firstMatch.isSelected)
    }

    func testSelectAllDuringExpansionDoesNotSelectFutureRows() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        rows.staticTexts["Design"].click()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(rows.staticTexts["Photos"].waitForExistence(timeout: 5))
        try fixture.withDirectoryReadsPaused {
            app.typeKey(.rightArrow, modifierFlags: .option)
            XCTAssertTrue(window.buttons["stopFileExpansion"].waitForExistence(timeout: 3))
            app.typeKey("a", modifierFlags: .command)
            XCTAssertTrue(rows.containing(.staticText, identifier: "draft.txt").firstMatch.isSelected)
            XCTAssertTrue(rows.containing(.staticText, identifier: "root.txt").firstMatch.isSelected)
        }
        XCTAssertTrue(rows.staticTexts["leaf.txt"].waitForExistence(timeout: 6))
        XCTAssertFalse(rows.containing(.staticText, identifier: "leaf.txt").firstMatch.isSelected)
        XCTAssertTrue((window.staticTexts["browserSummary"].value as? String)?.hasPrefix("共 7 项 · 已选 6 项目") == true)
    }

    func testStopWhileReadingKeepsSelectionAndIgnoresLateContents() throws {
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let app = try open(fixture)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        rows.staticTexts["Design"].click()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(rows.staticTexts["Photos"].waitForExistence(timeout: 5))
        try fixture.withDirectoryReadsPaused {
            app.typeKey(.rightArrow, modifierFlags: .option)
            let stop = window.buttons["stopFileExpansion"]
            XCTAssertTrue(stop.waitForExistence(timeout: 3), window.debugDescription)
            rows.staticTexts["root.txt"].click()
            stop.click()
            XCTAssertTrue(stop.waitForNonExistence(timeout: 3))
        }
        // Completing an independent read establishes that reading has resumed.
        rows.descendants(matching: .any)["fileDisclosure.Archive"].firstMatch.click()
        XCTAssertTrue(rows.staticTexts["old.txt"].waitForExistence(timeout: 6))
        XCTAssertTrue(rows.containing(.staticText, identifier: "root.txt").firstMatch.isSelected)
        XCTAssertTrue(rows.staticTexts["Photos"].exists)
        XCTAssertFalse(rows.staticTexts["leaf.txt"].exists)
    }
}
