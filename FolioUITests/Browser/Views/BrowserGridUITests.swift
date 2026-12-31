import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class BrowserGridUITests: XCTestCase {
    private func choose(_ name: String, in app: XCUIApplication) {
        let menu = app.windows.firstMatch.menuButtons["browserViewMenu"]
        XCTAssertTrue(menu.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        menu.click()
        app.menuItems[name].click()
    }

    func testRenameEditsFolderNameInsideEachTileAndCancels() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Work.2026")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Work.2026"].waitForExistence(timeout: 8))
        for kind in ["图标网格", "紧凑排列", "画廊", "瀑布流"] {
            choose(kind, in: app)
            let tile = window.buttons["gridItem.Work.2026"]
            XCTAssertTrue(tile.wait(for: \.isHittable, toEqual: true, timeout: 5))
            let frame = tile.frame
            tile.rightClick()
            window.menuItems["重命名…"].click()
            let field = window.textFields["itemName"]
            XCTAssertTrue(field.waitForExistence(timeout: 4), kind + window.debugDescription)
            XCTAssertTrue(frame.contains(CGPoint(x: field.frame.midX, y: field.frame.midY)), kind)
            XCTAssertEqual(window.sheets.count, 0)
            app.typeText("New Folder")
            XCTAssertEqual(field.value as? String, "New Folder", kind)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(field.waitForNonExistence(timeout: 4))
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        }
    }

    func testThumbnailMenusShareFileActionsAndPinState() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["A.txt", "B.txt"] { try Data().write(to: fixture.directory.appending(path: name)) }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["A.txt"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.click()
        let pin = window.buttons["sidebar.pin.B.txt"]
        for kind in ["图标网格", "紧凑排列", "画廊", "瀑布流"] {
            choose(kind, in: app)
            let item = window.buttons["gridItem.B.txt"]
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            XCTAssertFalse(window.menuButtons["manualOrderMenu"].exists)
            let wasPinned = pin.exists
            item.rightClick()
            XCTAssertTrue(app.menuItems["打开方式"].waitForExistence(timeout: 3), kind)
            app.menuItems[wasPinned ? "取消置顶" : "置顶"].click()
            XCTAssertTrue(pin.wait(for: \.exists, toEqual: !wasPinned, timeout: 4), kind)
            XCTAssertFalse(window.buttons["sidebar.pin.A.txt"].exists)
        }
    }

    func testFirstDoubleClickEntersGridFolderAndOpensItsDocument() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let name = "Folio-\(UUID().uuidString.prefix(8)).txt"
        let url = folder.appending(path: name)
        try Data("Grid document".utf8).write(to: url)
        let application = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: url))
        let editor = XCUIApplication(bundleIdentifier: try XCTUnwrap(Bundle(url: application)?.bundleIdentifier))
        let document = editor.windows.matching(NSPredicate(format: "title CONTAINS %@", name)).firstMatch
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Documents"].waitForExistence(timeout: 8))
        choose("图标网格", in: app)
        let directory = window.buttons["gridItem.Documents"]
        XCTAssertTrue(directory.waitForExistence(timeout: 5))
        directory.doubleClick()
        let file = window.buttons["gridItem." + name]
        XCTAssertTrue(file.waitForExistence(timeout: 5), window.debugDescription)
        file.doubleClick()
        XCTAssertTrue(document.waitForExistence(timeout: 10))
        document.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(document.waitForNonExistence(timeout: 4))
    }

    func testGridThumbnailFallbackSizeAndCompactSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        addTeardownBlock { @MainActor in fixture.cleanUp() }
        let photo = "A.png"
        let missing = "B-没有缩略图的文件.png"
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 240, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.1, green: 0.6, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
        let image = fixture.directory.appending(path: photo)
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(image as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        for name in [missing, "C.txt", "D.md", "E.pdf"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        addTeardownBlock { @MainActor in app.terminate() }
        let window = app.windows.firstMatch
        let listRow = window.outlineRows.containing(.staticText, identifier: missing).firstMatch
        XCTAssertTrue(listRow.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 720)
        defer { resizeWindow(window, toWidth: 720) }
        let listThumbnail = try fixture.waitForThumbnail()
        listRow.click()
        choose("图标网格", in: app)
        let cells = window.descendants(matching: .any)
        let first = cells["gridItem." + photo].firstMatch
        let second = cells["gridItem." + missing].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(second.isHittable && second.isSelected, window.debugDescription)
        _ = try fixture.waitForThumbnail(after: [listThumbnail])
        let original = second.frame.height
        window.menuButtons["gridIconSize"].click()
        app.menuItems["大图标"].click()
        XCTAssertGreaterThan(second.frame.height, original)
        resizeWindow(window, toWidth: 520)
        XCTAssertTrue(second.isHittable && second.isSelected)
        captureWindow(window, named: "T208 窄窗大图标，缩略图与损坏图片回退")
        resizeWindow(window, toWidth: 720)
        choose("紧凑排列", in: app)
        XCTAssertTrue(second.isSelected && second.isHittable)
        XCTAssertLessThan(second.frame.height, original)
        XCTAssertLessThan(first.frame.midX, second.frame.midX)
        XCUIElement.perform(withKeyModifiers: .command) { first.click() }
        XCTAssertTrue(first.isSelected && second.isSelected, window.debugDescription)
        captureWindow(window, named: "T208 多列紧凑排列和追加选择")
        choose("列表", in: app)
        XCTAssertTrue(listRow.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertEqual(window.outlineRows.allElementsBoundByIndex.filter(\.isSelected).count, 2)
        XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: missing)), Data(missing.utf8))
    }

    func testKeyboardAndReadOnlySearchUseSameResources() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Report1.txt", "Report2.txt"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let start = window.outlineRows.staticTexts["Report1.txt"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.click()
        choose("紧凑排列", in: app)
        let first = window.buttons["gridItem.Report1.txt"]
        let second = window.buttons["gridItem.Report2.txt"]
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 4))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(second.wait(for: \.isSelected, toEqual: true, timeout: 4))
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(second.isSelected)
        app.typeKey("f", modifierFlags: .command)
        let query = app.textFields["fullSearchQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.click()
        query.typeText("Report")
        app.checkBoxes["fullSearchTraverse"].click()
        let hit = app.buttons["fullSearchResult.Report1.txt"]
        XCTAssertTrue(hit.waitForExistence(timeout: 8))
        app.menuButtons["searchViewMenu"].click()
        app.menuItems["图标网格"].click()
        XCTAssertTrue(hit.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertEqual(query.value as? String, "Report")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "T208 搜索网格只读定位"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        hit.click()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(second.isSelected)
    }

    func testPagedDirectoryKeepsSelectedFileOnScreen() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for index in 1...160 {
            try Data().write(to: fixture.directory.appending(path: "File\(index).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let start = window.outlineRows.staticTexts["File1.txt"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.click()
        app.typeKey(.end, modifierFlags: [])
        let end = window.outlineRows.containing(.staticText, identifier: "File160.txt").firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 6))
        end.click()
        for name in ["图标网格", "紧凑排列", "列表"] {
            choose(name, in: app)
            let item = name == "列表" ? end : window.descendants(matching: .any)["gridItem.File160.txt"].firstMatch
            XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5), window.debugDescription)
            XCTAssertTrue(item.isSelected)
            captureWindow(window, named: "T208 第160个文件 · " + name)
        }
    }
}
