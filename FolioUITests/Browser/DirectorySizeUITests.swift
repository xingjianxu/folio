import XCTest

@MainActor
final class DirectorySizeUITests: XCTestCase {
    func testOnlyFilesShowSizesAndTreeStaysInNameOrder() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        func create(_ name: String) throws -> URL {
            let url = fixture.directory.appending(path: name)
            try files.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }
        let empty = try create("Empty")
        let large = try create("Large")
        try Data(repeating: 5, count: 8000).write(to: large.appending(path: "data"))
        try Data(repeating: 3, count: 2000).write(to: fixture.directory.appending(path: "A.txt"))
        try Data(repeating: 4, count: 4000).write(to: fixture.directory.appending(path: "B.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let menus = window.menuButtons
        let options = menus["directorySizeOptions"]
        let row = menus["directorySize.Empty"]
        let tree = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.tree.'"))
        let names = window.outlineRows.staticTexts
        func choose(_ menu: XCUIElement, _ title: String) {
            XCTAssertTrue(menu.exists || menu.waitForExistence(timeout: 5), window.debugDescription)
            menu.click()
            let item = app.menuItems[title]
            XCTAssertTrue(item.exists || item.waitForExistence(timeout: 3), app.debugDescription)
            item.click()
        }
        func expect(_ menu: XCUIElement, _ label: String) {
            if menu.exists, menu.value as? String == label { return }
            let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", label), object: menu)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 5), .completed, window.debugDescription)
        }

        XCTAssertTrue(names["Empty"].waitForExistence(timeout: 10))
        choose(options, "始终自动计算")
        let expand = window.buttons.matching(NSPredicate(format: "label == '展开Fixture'")).firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 3), window.debugDescription)
        expand.click()
        XCTAssertTrue(tree["Large"].waitForExistence(timeout: 5))
        choose(options, "从大到小")
        expect(options, "降序")
        XCTAssertLessThan(names["B.txt"].frame.midY, names["A.txt"].frame.midY)
        XCTAssertLessThan(names["Empty"].frame.midY, names["Large"].frame.midY)
        XCTAssertLessThan(tree["Empty"].frame.midY, tree["Large"].frame.midY)
        XCTAssertTrue(names[Int64(2000).formatted(.byteCount(style: .file))].exists, window.debugDescription)
        XCTAssertTrue(names[Int64(4000).formatted(.byteCount(style: .file))].exists)
        XCTAssertFalse(row.exists)
        XCTAssertFalse(menus["directorySize.Large"].exists)
        XCTAssertFalse(menus["treeSize.Empty"].exists)
        XCTAssertFalse(menus["treeSize.Large"].exists)
        XCTAssertFalse(names[Int64(8000).formatted(.byteCount(style: .file))].exists)
        let summary = window.staticTexts["browserSummary"]
        XCTAssertTrue((summary.value as? String)?.contains("另有 2 项大小未知") == true, window.debugDescription)
        captureWindow(window, named: "自动统计策略下仅文件显示大小，目录树保持名称顺序")
        choose(options, "从小到大")
        expect(options, "升序")
        XCTAssertLessThan(names["A.txt"].frame.midY, names["B.txt"].frame.midY)

        choose(options, "仅手动计算")
        choose(menus["browserViewMenu"], "空间占用树状图")
        expect(row, "未计算")
        try fixture.withDirectoryReadsPaused {
            choose(row, "计算目录大小")
            expect(row, "计算中…")
            choose(row, "取消计算")
            expect(row, "已取消")
        }
        choose(row, "计算目录大小")
        expect(row, "空目录")
        try Data(repeating: 1, count: 5000).write(to: empty.appending(path: "new"))
        choose(row, "重新计算")
        let measured = Int64(5000).formatted(.byteCount(style: .file))
        expect(row, measured)
        window.buttons["treemapList"].click()
        XCTAssertTrue(names["Empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
        XCTAssertFalse(menus["treeSize.Empty"].exists)
        XCTAssertFalse(names[measured].exists)
        captureWindow(window, named: "从树状图返回后目录行不显示已缓存的大小")
    }
}
