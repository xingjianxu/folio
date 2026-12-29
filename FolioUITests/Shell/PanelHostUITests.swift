import XCTest

@MainActor
final class PanelHostUITests: XCTestCase {
    private func open(_ action: String, in app: XCUIApplication) {
        let menu = app.windows.firstMatch.descendants(matching: .any)["paneDirection"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.click()
        let command = app.menuItems[action]
        XCTAssertTrue(command.waitForExistence(timeout: 3))
        XCTAssertTrue(command.isEnabled)
        command.click()
    }

    private func follow(_ action: String, in app: XCUIApplication, index: Int = 0) {
        let menu = app.windows.firstMatch.descendants(matching: .any)
            .matching(identifier: "toolFollowMenu").element(boundBy: index)
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.click()
        let command = app.menuItems[action]
        XCTAssertTrue(command.waitForExistence(timeout: 3), app.debugDescription)
        command.click()
    }

    func testFollowPreviewByPaneIdentityAndRecoverFromClosedSource() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Alpha", "Beta"] {
            let folder = fixture.directory.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("From \(name)".utf8).write(to: folder.appending(path: "Same.txt"))
        }
        try Data("Another".utf8).write(to: fixture.directory.appending(path: "Alpha/Other.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let rows = window.outlineRows.staticTexts
        func content(_ text: String) -> XCUIElement {
            window.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
        }
        XCTAssertTrue(rows["Alpha"].waitForExistence(timeout: 8))
        rows["Alpha"].doubleClick()
        XCTAssertTrue(rows["Other.txt"].waitForExistence(timeout: 5))
        rows["Other.txt"].click()
        open("新建预览面板", in: app)
        XCTAssertTrue(content("Another").waitForExistence(timeout: 6))
        rows["Same.txt"].click()
        XCTAssertTrue(content("From Alpha").waitForExistence(timeout: 6))
        follow("固定到左栏 · Alpha", in: app)
        open("向下拆分面板", in: app)
        XCTAssertTrue(rows["Beta"].waitForExistence(timeout: 6))
        rows["Beta"].doubleClick()
        let same = rows.matching(identifier: "Same.txt")
        XCTAssertTrue(same.element(boundBy: 1).waitForExistence(timeout: 6))
        same.element(boundBy: 1).click()
        XCTAssertTrue(content("From Alpha").waitForExistence(timeout: 6))
        XCTAssertFalse(content("From Beta").exists)
        captureWindow(window, named: "T118 固定上栏后在下栏选择同名文件")
        open("交换源和目标", in: app)
        open("关闭当前面板", in: app)
        XCTAssertTrue(window.staticTexts["toolSourceMissing"].waitForExistence(timeout: 5))
        XCTAssertFalse(content("From Beta").exists)
        captureWindow(window, named: "T118 来源已关闭，未跳转到同名文件")
        follow("自动跟随", in: app)
        XCTAssertTrue(content("From Beta").waitForExistence(timeout: 6))
        captureWindow(window, named: "T118 恢复自动跟随后展示活动栏文件")
    }

    func testTwoLocalPreviewsKeepSeparateFilesAndRejectReplacementOnRestore() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let first = fixture.directory.appending(path: "A 中文.txt")
        let second = fixture.directory.appending(path: "B.txt")
        try Data("Sailing".utf8).write(to: first)
        try Data("Hiking".utf8).write(to: second)
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        func content(_ text: String) -> XCUIElement {
            window.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
        }
        for file in [first, second] {
            let row = window.outlineRows.staticTexts[file.lastPathComponent]
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            row.click()
            open("新建预览面板", in: app)
            follow("独立，保留当前内容", in: app, index: file == first ? 0 : 1)
        }
        let a = content("Sailing")
        let b = content("Hiking")
        XCTAssertTrue(a.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertTrue(b.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        XCTAssertEqual(window.buttons.matching(identifier: "sidebar.section.tree").count, 1)
        XCTAssertEqual(window.staticTexts.matching(identifier: "panePreviewTitle").count, 2)
        XCTAssertFalse(window.staticTexts["paneTarget"].exists)
        captureWindow(window, named: "T115 两份独立的本机预览")
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
        try FileManager.default.moveItem(at: first, to: fixture.root.appending(path: "original"))
        try Data("Replacement".utf8).write(to: first)
        app.launch()
        XCTAssertTrue(b.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertTrue(window.staticTexts["panePreviewUnavailable"].waitForExistence(timeout: 5))
        XCTAssertFalse(content("Replacement").exists)
        captureWindow(window, named: "T115 重启后原路径换了文件，另一份预览保持")
        window.buttons.matching(identifier: "closeToolPane").element(boundBy: 0).click()
        XCTAssertTrue(window.staticTexts["panePreviewUnavailable"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(b.waitForExistence(timeout: 6))
    }

    func testInspectorAndJobPanelLeaveOneTreeAndOneBrowser() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data("Test".utf8).write(to: fixture.directory.appending(path: "Summary.txt"))
        try Data("Other".utf8).write(to: fixture.directory.appending(path: "Other.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let row = window.outlineRows.staticTexts["Summary.txt"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        open("新建检查器面板", in: app)
        open("新建任务面板", in: app)
        let name = window.descendants(matching: .any)["inspectorName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(name.label.contains("Summary.txt"))
        XCTAssertTrue(window.staticTexts["暂无后台任务"].waitForExistence(timeout: 5))
        XCTAssertEqual(window.buttons.matching(identifier: "sidebar.section.tree").count, 1)
        XCTAssertEqual(window.outlines.count, 1)
        captureWindow(window, named: "T115 浏览、检查器和后台任务共用单一目录树")
        follow("独立，保留当前内容", in: app)
        follow("固定到面板 1 · Fixture", in: app, index: 1)
        window.outlineRows.staticTexts["Other.txt"].click()
        XCTAssertEqual(name.label, "名称，Summary.txt")
        captureWindow(window, named: "T118 检查器保留上个选区，任务绑定浏览栏")
        follow("自动跟随", in: app)
        XCTAssertTrue(name.wait(for: \.label, toEqual: "名称，Other.txt", timeout: 4))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(window.staticTexts["paneJobsTitle"].waitForNonExistence(timeout: 4))
        XCTAssertFalse(name.exists)
        XCTAssertTrue(row.exists)
    }
}
