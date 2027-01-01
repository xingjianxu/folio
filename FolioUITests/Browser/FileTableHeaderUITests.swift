import XCTest

extension XCUIElement {
    @MainActor func fileHeader(_ title: String) -> XCUIElement {
        outlines.buttons[title].firstMatch
    }
}

@MainActor
final class FileTableHeaderUITests: XCTestCase {
    func testHeaderTogglesKeepSortSelectionAndShareTheColumnEditor() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let a = fixture.directory.appending(path: "A.txt")
        let b = fixture.directory.appending(path: "B.txt")
        try Data([1]).write(to: a)
        try Data([1, 2]).write(to: b)
        let modified = timeval(tv_sec: 1_700_000_000, tv_usec: 0)
        XCTAssertEqual(utimes(a.path, [timeval(tv_sec: 1_701_000_000, tv_usec: 0), modified]), 0)
        XCTAssertEqual(utimes(b.path, [timeval(tv_sec: 1_702_000_000, tv_usec: 0), modified]), 0)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlineRows.containing(.staticText, identifier: "A.txt").firstMatch
        let name = window.fileHeader("名称")
        let size = window.fileHeader("大小")
        let kind = window.fileHeader("类型")
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        let accessed = window.fileHeader("访问时间")
        let newer = window.outlineRows.staticTexts["B.txt"]
        XCTAssertEqual(accessed.value as? String, "降序")
        XCTAssertLessThan(newer.frame.midY, row.frame.midY)
        row.staticTexts["A.txt"].click()
        size.click()
        XCTAssertEqual(size.value as? String, "降序")
        size.rightClick()
        XCTAssertTrue(window.menuItems["恢复默认"].waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertFalse(window.menuItems["名称"].isEnabled, "名称不可隐藏。\(window.debugDescription)")
        XCTAssertFalse(window.menuItems["打开方式"].exists, "右键表头不应打开文件菜单。\(window.debugDescription)")
        window.menuItems["大小"].click()
        XCTAssertTrue(size.waitForNonExistence(timeout: 3))
        XCTAssertTrue(row.isSelected)
        XCTAssertLessThan(window.outlineRows.staticTexts["B.txt"].frame.midY, row.frame.midY)
        XCUIElement.perform(withKeyModifiers: .control) { kind.click() }
        XCTAssertTrue(window.menuItems["大小"].waitForExistence(timeout: 3), window.debugDescription)
        window.menuItems["大小"].click()
        XCTAssertTrue(size.waitForExistence(timeout: 3))
        XCTAssertEqual(size.value as? String, "降序")
        XCTAssertLessThan(size.frame.midX, kind.frame.midX)
        XCTAssertTrue(row.isSelected)
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["列表列设置…"].click()
        app.buttons["hideColumn.大小"].click()
        app.buttons["saveListColumns"].click()
        XCTAssertTrue(size.waitForNonExistence(timeout: 3))
        name.rightClick()
        app.menuItems["恢复默认"].click()
        XCTAssertTrue(size.waitForExistence(timeout: 3))
        XCTAssertLessThan(size.frame.midX, kind.frame.midX)
        XCTAssertLessThan(kind.frame.midX, accessed.frame.midX)
        accessed.click()
        XCTAssertEqual(accessed.value as? String, "降序")
        XCTAssertLessThan(newer.frame.midY, row.frame.midY)
        accessed.click()
        XCTAssertEqual(accessed.value as? String, "升序")
        XCTAssertLessThan(row.frame.midY, newer.frame.midY)
    }

    func testEmptyFolderColumnChoiceSurvivesRelaunch() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: "cn.bixlab.Folio.ViewTests." + fixture.root.lastPathComponent)
            fixture.cleanUp()
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["--test-persist-views"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let empty = window.staticTexts["此文件夹为空"]
        let name = window.fileHeader("名称")
        let kind = window.fileHeader("类型")
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        name.rightClick()
        app.menuItems["类型"].click()
        XCTAssertTrue(kind.waitForNonExistence(timeout: 3))
        app.terminate()
        app.launch()
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        XCTAssertTrue(name.exists)
        XCTAssertFalse(kind.exists)
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["列表列设置…"].click()
        app.buttons["addColumn.类型"].click()
        app.buttons["saveListColumns"].click()
        XCTAssertTrue(kind.waitForExistence(timeout: 3))
    }

    func testAttributeSubmenuLoadsBeforeAnyAttributeIsDisplayed() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data([1]).write(to: fixture.directory.appending(path: "Draft.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Draft.txt"].waitForExistence(timeout: 8))
        let rating = window.fileHeader("评分")
        XCTAssertFalse(rating.exists)
        for adding in [true, false] {
            window.fileHeader("名称").rightClick()
            let submenu = app.menuItems["属性列"]
            XCTAssertTrue(submenu.waitForExistence(timeout: 3), app.debugDescription)
            submenu.hover()
            let choice = app.menuItems["评分"]
            XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
            choice.click()
            XCTAssertTrue(adding ? rating.waitForExistence(timeout: 5) : rating.waitForNonExistence(timeout: 5))
        }
    }

    func testHeaderAffectsOnlyTheClickedSplitPane() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Notes.md"].waitForExistence(timeout: 6))
        resizeWindow(window, toWidth: 900)
        app.typeKey("d", modifierFlags: [.control, .shift, .command])
        let left = window.outlines["目标面板文件列表"]
        let right = window.outlines["源面板文件列表"]
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertLessThan(left.frame.minX, right.frame.minX)
        left.buttons["名称"].rightClick()
        app.menuItems["大小"].click()
        let panes = window.outlines.allElementsBoundByIndex.filter { $0.buttons["名称"].exists }
            .sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(panes.count, 2)
        XCTAssertFalse(panes[0].buttons["大小"].exists)
        XCTAssertTrue(panes[1].buttons["大小"].exists)
    }

    func testEmptyTableKeepsLayoutWhenFirstItemAppearsAndResetsToAutomatic() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        let name = window.fileHeader("名称")
        let kind = window.fileHeader("类型")
        let size = window.fileHeader("大小")
        XCTAssertTrue(name.waitForExistence(timeout: 4), window.debugDescription)
        let original = name.frame.width
        let divider = name.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5))
        divider.click(forDuration: 0.2, thenDragTo: divider.withOffset(.init(dx: -60, dy: 0)))
        let resized = name.frame.width
        XCTAssertEqual(resized, original - 60, accuracy: 2)
        let start = kind.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.4, thenDragTo: size.coordinate(withNormalizedOffset: .init(dx: 0.05, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertLessThan(kind.frame.minX, size.frame.minX)
        try Data([1]).write(to: fixture.directory.appending(path: "First.txt"))
        XCTAssertTrue(window.outlineRows.staticTexts["First.txt"].waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 720)
        XCTAssertEqual(name.frame.width, resized, accuracy: 1)
        XCTAssertLessThan(kind.frame.minX, size.frame.minX)
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["列表列设置…"].click()
        app.buttons["恢复默认"].click()
        XCTAssertTrue(app.buttons["saveListColumns"].waitForNonExistence(timeout: 3))
        XCTAssertLessThan(size.frame.minX, kind.frame.minX)
        resizeWindow(window, toWidth: 900)
        XCTAssertEqual(name.frame.width, original, accuracy: 1)
    }

    func testResizeReorderAndFitWithoutSorting() {
        continueAfterFailure = false
        let app = launchFolio(arguments: ["--test-sort-group-items", "-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 900)
        let name = window.fileHeader("名称")
        let kind = window.fileHeader("类型")
        let size = window.fileHeader("大小")
        let notes = window.outlineRows.staticTexts["Notes.md"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(kind.waitForExistence(timeout: 3), window.outlines.firstMatch.debugDescription)
        let original = name.frame
        let kindFrame = kind.frame
        let sizeFrame = size.frame
        let y = notes.frame.midY
        let divider = name.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5))
        divider.click(forDuration: 0.15, thenDragTo: divider.withOffset(.init(dx: 40, dy: 0)))
        XCTAssertEqual(name.frame.width, original.width + 40, accuracy: 2, window.outlines.firstMatch.debugDescription)
        XCTAssertEqual(kind.frame.minX, kindFrame.minX + 40, accuracy: 2)
        XCTAssertEqual(kind.frame.width, kindFrame.width, accuracy: 1)
        XCTAssertEqual(size.frame.width, sizeFrame.width, accuracy: 1)
        XCTAssertEqual(notes.frame.midY, y, accuracy: 1)
        let next = name.frame.width
        name.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5)).doubleClick()
        XCTAssertLessThan(name.frame.width, next)
        XCTAssertEqual(kind.frame.width, kindFrame.width, accuracy: 1)
        let start = kind.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.4, thenDragTo: size.coordinate(withNormalizedOffset: .init(dx: 0.05, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertLessThan(kind.frame.minX, size.frame.minX)
        XCTAssertEqual(notes.frame.midY, y, accuracy: 1)
        captureWindow(window, named: "原生列调宽与重排")
    }
}
