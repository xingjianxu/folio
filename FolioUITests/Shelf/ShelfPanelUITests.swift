import XCTest

@MainActor
final class ShelfPanelUITests: XCTestCase {
    private func openPanel(_ app: XCUIApplication) {
        let menu = app.windows.firstMatch.descendants(matching: .any)["paneDirection"]
        XCTAssertTrue(menu.waitForExistence(timeout: 6))
        menu.click()
        app.windows.firstMatch.menuItems["新建暂存面板"].click()
        XCTAssertTrue(app.staticTexts["paneShelfTitle"].waitForExistence(timeout: 5))
    }

    func testCollectAcrossThreeFoldersAndContinueBrowsing() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folders = ["Alpha", "Bravo", "Charlie"]
        for folder in folders {
            let directory = fixture.directory.appending(path: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(folder.utf8).write(to: directory.appending(path: "\(folder).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlines["源面板文件列表"].outlineRows.staticTexts
        XCTAssertTrue(rows["Alpha"].waitForExistence(timeout: 8))
        openPanel(app)
        for folder in folders {
            let name = "\(folder).txt"
            XCTAssertTrue(rows[folder].waitForExistence(timeout: 5))
            rows[folder].doubleClick()
            XCTAssertTrue(rows[name].waitForExistence(timeout: 5))
            if folder == "Bravo" {
                rows[name].rightClick()
                window.menuItems["加入暂存区"].click()
            } else {
                rows[name].click()
                app.typeKey("s", modifierFlags: [.command, .shift])
            }
            XCTAssertTrue(window.buttons["shelfPreview-\(name)"].waitForExistence(timeout: 5), window.debugDescription)
            app.typeKey(.upArrow, modifierFlags: .command)
        }
        XCTAssertTrue(rows["Alpha"].waitForExistence(timeout: 5))
        rows["Alpha"].doubleClick()
        XCTAssertTrue(rows["Alpha.txt"].waitForExistence(timeout: 5))
        rows["Alpha.txt"].click()
        app.typeKey("s", modifierFlags: [.command, .shift])
        let status = window.buttons["shelfStatus"]
        XCTAssertTrue(status.wait(for: \.label, toEqual: "暂存区，3 项", timeout: 4))
        captureWindow(window, named: "三个目录收集后再次加入 Alpha 并定位原行")
        let a = window.buttons["shelfPreview-Alpha.txt"]
        let b = window.buttons["shelfPreview-Bravo.txt"]
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        window.staticTexts["shelfEntry-Bravo.txt"].rightClick()
        window.menuItems["移到开头"].click()
        XCTAssertLessThan(b.frame.midY, a.frame.midY)
        window.buttons["shelfRemove-Charlie.txt"].click()
        XCTAssertTrue(status.wait(for: \.label, toEqual: "暂存区，2 项", timeout: 4))
        rows["Alpha.txt"].click()
        app.typeKey(.upArrow, modifierFlags: .command)
        XCTAssertTrue(rows["Bravo"].waitForExistence(timeout: 5))
        captureWindow(window, named: "调整顺序与移除引用后返回上级")
        for folder in folders {
            let url = fixture.directory.appending(path: "\(folder)/\(folder).txt")
            XCTAssertEqual(try Data(contentsOf: url), Data(folder.utf8))
        }
    }

    func testGroupMembershipPersistsAndDeletingAGroupKeepsReferences() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let names = ["A.txt", "B.txt"]
        for name in names {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlines["源面板文件列表"].outlineRows.staticTexts
        XCTAssertTrue(rows["A.txt"].waitForExistence(timeout: 8))
        openPanel(app)
        func collect(_ name: String) {
            rows[name].click()
            app.typeKey("s", modifierFlags: [.command, .shift])
            XCTAssertTrue(window.buttons["shelfPreview-\(name)"].waitForExistence(timeout: 5))
        }
        for name in names { collect(name) }

        let groups = window.menuButtons["shelfGroups"]
        let a = window.menuButtons["shelfGroup-A.txt"]
        let b = window.menuButtons["shelfGroup-B.txt"]
        groups.click()
        app.menuItems["新建分组…"].click()
        let field = app.textFields.firstMatch
        let create = app.buttons["创建分组"]
        XCTAssertTrue(create.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(create.isEnabled)
        field.click()
        field.typeText("Draft")
        create.click()
        XCTAssertTrue(a.waitForExistence(timeout: 4), window.debugDescription)
        a.click()
        app.menuItems["Draft"].click()
        XCTAssertEqual(a.value as? String, "Draft")
        XCTAssertEqual(b.value as? String, "未分组")
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        collect("A.txt")
        XCTAssertEqual(window.buttons["shelfStatus"].label, "暂存区，2 项")
        window.staticTexts["shelfEntry-B.txt"].rightClick()
        app.menuItems["移到开头"].click()
        XCTAssertLessThan(b.frame.midY, a.frame.midY)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
        app.launch()
        XCTAssertTrue(a.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertLessThan(b.frame.midY, a.frame.midY)
        XCTAssertEqual(a.value as? String, "Draft")
        a.click()
        app.menuItems["未分组"].click()
        XCTAssertEqual(a.value as? String, "未分组")
        b.click()
        app.menuItems["Draft"].click()
        XCTAssertEqual(b.value as? String, "Draft")
        groups.click()
        app.menuItems["删除分组「Draft」…"].click()
        let confirm = app.buttons["删除分组"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4), app.debugDescription)
        confirm.click()
        XCTAssertTrue(a.waitForNonExistence(timeout: 4))
        XCTAssertLessThan(window.buttons["shelfPreview-B.txt"].frame.midY,
                          window.buttons["shelfPreview-A.txt"].frame.midY)
        XCTAssertEqual(window.buttons["shelfStatus"].label, "暂存区，2 项")
        for name in names {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(name.utf8))
        }
    }

    func testShiftDraggingOverAnotherRowAppendsOnlyToTheShelf() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlines["源面板文件列表"].outlineRows.staticTexts
        XCTAssertTrue(rows["A.txt"].waitForExistence(timeout: 8))
        openPanel(app)
        let center = CGVector(dx: 0.5, dy: 0.5)
        let target = window.staticTexts["拖入文件或按 ⇧⌘S 加入选区"]
        XCUIElement.perform(withKeyModifiers: .shift) {
            rows["A.txt"].coordinate(withNormalizedOffset: center).click(
                forDuration: 0.2, thenDragTo: target.coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.8
            )
        }
        XCTAssertTrue(window.buttons["shelfPreview-A.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(window.buttons["shelfPreview-B.txt"].waitForExistence(timeout: 5))
        captureWindow(window, named: "按住 Shift 划过第二行，两份引用一起加入常驻面板")
        let a = window.staticTexts["shelfEntry-A.txt"]
        let b = window.staticTexts["shelfEntry-B.txt"]
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        b.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.3, thenDragTo: a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)),
            withVelocity: .slow, thenHoldForDuration: 0.4
        )
        XCTAssertLessThan(b.frame.midY, a.frame.midY)
        captureWindow(window, named: "在常驻面板内向上拖动 B 调整引用顺序")
        for name in ["A.txt", "B.txt"] {
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: name)), Data(name.utf8))
        }
    }

    func testDropPreviewAndRejectReplacementAfterRelaunch() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let original = fixture.directory.appending(path: "Note.txt")
        try Data("Sailing".utf8).write(to: original)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.outlines["源面板文件列表"].outlineRows.staticTexts["Note.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let center = CGVector(dx: 0.5, dy: 0.5)
        row.coordinate(withNormalizedOffset: center).click(
            forDuration: 0.2, thenDragTo: window.buttons["shelfStatus"].coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.8
        )
        let preview = app.buttons["shelfPreview-Note.txt"]
        XCTAssertTrue(preview.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(try Data(contentsOf: original), Data("Sailing".utf8))
        preview.click()
        func content(_ value: String) -> XCUIElement {
            app.textViews.matching(NSPredicate(format: "value CONTAINS %@", value)).firstMatch
        }
        XCTAssertTrue(content("Sailing").waitForExistence(timeout: 6), app.debugDescription)
        captureWindow(app.popovers.firstMatch, named: "拖入暂存浮层后预览原件")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.popovers.firstMatch.waitForNonExistence(timeout: 4))
        openPanel(app)
        XCTAssertTrue(preview.waitForExistence(timeout: 4))
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
        try FileManager.default.moveItem(at: original, to: fixture.root.appending(path: "original"))
        try Data("Replacement".utf8).write(to: original)
        app.launch()
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        preview.click()
        XCTAssertTrue(app.staticTexts["shelfPreviewUnavailable"].waitForExistence(timeout: 6))
        XCTAssertFalse(content("Replacement").exists)
        captureWindow(window, named: "重开常驻暂存面板后拒绝同名替代文件")
        window.buttons["closeToolPane"].click()
        XCTAssertTrue(window.staticTexts["paneShelfTitle"].waitForNonExistence(timeout: 4))
        row.click()
        app.typeKey("b", modifierFlags: [.command, .option])
        XCTAssertTrue(preview.waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(app.popovers.firstMatch, named: "快捷键打开浮层后显示失效原因")
    }
}
