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
        let sizeHeader = window.staticTexts["大小"]
        let viewMenu = menus["browserViewMenu"]
        let previewSettings = menus["previewSizeSettings"]
        let treemapSettings = menus["treemapSizeSettings"]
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
        XCTAssertTrue(sizeHeader.exists)
        XCTAssertFalse(menus["directorySizeOptions"].exists)
        XCTAssertFalse(treemapSettings.exists)
        // Keep the tree rows in the visible sidebar even at the minimum window height.
        window.buttons["sidebar.section.locations"].click()
        let expand = window.buttons.matching(NSPredicate(format: "label == '展开Fixture'")).firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 3), window.debugDescription)
        expand.click()
        XCTAssertTrue(tree["Large"].waitForExistence(timeout: 5))
        sizeHeader.click()
        XCTAssertEqual(sizeHeader.value as? String, "降序", window.debugDescription)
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
        captureWindow(window, named: "大小降序仅显示文件大小，目录树保持名称顺序")
        sizeHeader.click()
        XCTAssertEqual(sizeHeader.value as? String, "升序")
        XCTAssertLessThan(names["A.txt"].frame.midY, names["B.txt"].frame.midY)

        window.staticTexts["名称"].click()
        XCTAssertEqual(window.staticTexts["名称"].value as? String, "升序")
        XCTAssertNotEqual(sizeHeader.value as? String, "升序")
        names["Empty"].click()
        choose(viewMenu, "画廊")
        expect(previewSettings, "自动识别磁盘类型")
        choose(previewSettings, "仅手动计算")
        XCTAssertTrue(window.buttons["计算占用"].waitForExistence(timeout: 4))
        choose(viewMenu, "空间占用树状图")
        expect(treemapSettings, "仅手动计算")
        expect(row, "未计算")
        choose(treemapSettings, "始终自动计算")
        expect(row, "空目录")
        choose(viewMenu, "画廊")
        expect(previewSettings, "始终自动计算")
        XCTAssertTrue(window.staticTexts["逻辑大小 0 字节"].waitForExistence(timeout: 4))
        choose(previewSettings, "自动识别磁盘类型")
        choose(viewMenu, "空间占用树状图")
        expect(treemapSettings, "自动识别磁盘类型")
        choose(treemapSettings, "仅手动计算")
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
        XCTAssertFalse(treemapSettings.exists)
        XCTAssertTrue(sizeHeader.exists)
        captureWindow(window, named: "从树状图返回后目录行不显示已缓存的大小")
    }
}
