import AppKit
import XCTest

@MainActor
final class FileContextMenuUITests: XCTestCase {
    // XCTest exposes the menu item's title but not AppKit's key equivalent.
    // Look for text strokes in the trailing column of these short, leaf items.
    // Scale by row height and compare local contrast to work in either appearance.
    private func checkHint(_ item: XCUIElement, shown: Bool,
                           file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(item.waitForExistence(timeout: 4), file: file, line: line)
        XCTAssertTrue(item.isEnabled, file: file, line: line)
        let image = try XCTUnwrap(NSBitmapImageRep(data: item.screenshot().pngRepresentation))
        let height = image.pixelsHigh
        let width = image.pixelsWide
        guard height >= 8, width > 2 * height else {
            return XCTFail("菜单项截图尺寸异常 \(width) × \(height)", file: file, line: line)
        }
        let inset = height / 6
        var strokes = 0
        for x in (width - height * 5 / 4)..<(width - inset) {
            let values = (inset..<(height - inset)).compactMap { y in
                image.colorAt(x: x, y: y)?.usingColorSpace(.genericGray)?.whiteComponent
            }
            if let low = values.min(), let high = values.max(), high - low > 0.12 { strokes += 1 }
        }
        XCTAssertEqual(strokes >= height / 8, shown,
                       "\(item.title) 快捷键栏有 \(strokes) 列笔画，截图 \(width) × \(height)", file: file, line: line)
    }

    // Measure visible artwork, excluding the transparent edges of the folder
    // and the larger hit area of the disclosure button.
    private func checkDisclosureGaps(_ row: XCUIElement, innerEdge: CGFloat,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let image = try XCTUnwrap(NSBitmapImageRep(data: row.screenshot().pngRepresentation))
        let scale = CGFloat(image.pixelsHigh) / row.frame.height
        let mid = image.pixelsHigh / 2
        func color(_ x: Int, _ y: Int) throws -> NSColor {
            try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        }
        let background = try color(Int(27 * scale), mid)
        func visible(_ x: Int, _ y: Int) throws -> Bool {
            let pixel = try color(x, y)
            return max(abs(pixel.redComponent - background.redComponent),
                       abs(pixel.greenComponent - background.greenComponent),
                       abs(pixel.blueComponent - background.blueComponent)) > 0.15
        }
        let band = (mid - Int(5 * scale))..<(mid + Int(5 * scale))
        let arrow = try (Int(10 * scale)..<Int(26 * scale)).filter { x in
            try band.contains { try visible(x, $0) }
        }
        let icon = try XCTUnwrap((Int(28 * scale)..<Int(38 * scale)).first { try visible($0, mid) })
        let left = try XCTUnwrap(arrow.first) - Int(innerEdge * scale)
        let right = try icon - XCTUnwrap(arrow.last) - 1
        XCTAssertEqual(left, right, accuracy: 1, "展开箭头两侧的可见间距（像素）", file: file, line: line)
    }

    func testMenuOutlinesFilesAndFoldersWithoutReplacingSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try FileManager.default.createDirectory(at: fixture.directory.appending(path: "0-Folder"),
                                                withIntermediateDirectories: false)
        for name in ["A.txt", "B.txt", "C.txt", "0-Folder/Child.txt"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let folder = rows.containing(.staticText, identifier: "0-Folder").firstMatch
        let a = rows.containing(.staticText, identifier: "A.txt").firstMatch
        let b = rows.containing(.staticText, identifier: "B.txt").firstMatch
        let c = rows.containing(.staticText, identifier: "C.txt").firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 8))

        // Sample empty space between the name and the pointer, in points.
        // The two edges distinguish an outline from a solid selection, and
        // the next pixels distinguish an inset selection from a plain one.
        func samples(_ row: XCUIElement, leading: Bool = false) throws -> [NSColor] {
            let image = try XCTUnwrap(NSBitmapImageRep(data: row.screenshot().pngRepresentation))
            let height = image.pixelsHigh
            let scale = CGFloat(height) / row.frame.height
            if leading {
                // Cross the left border and gap before the disclosure arrow.
                return try [4.5, 5.5, 6.5, 8.5].map { x in
                    try XCTUnwrap(image.colorAt(x: Int(x * scale), y: height / 2)?.usingColorSpace(.sRGB))
                }
            }
            let gap = Int(1.5 * scale)
            return try [0, gap, height / 2, height - 1 - gap, height - 1].map { y in
                try XCTUnwrap(image.colorAt(x: image.pixelsWide / 4, y: y)?.usingColorSpace(.sRGB))
            }
        }
        a.click()
        folder.rightClick()
        XCTAssertTrue(window.menuItems["打开文件夹"].waitForExistence(timeout: 3))
        // Compare with the live selection, including graphite accents.
        let highlight = try samples(a)[2]
        let background = try samples(b)[2]
        func stripe(_ row: XCUIElement, leading: Bool = false) throws -> [Bool] {
            try samples(row, leading: leading).map { color in
                func distance(to other: NSColor) -> CGFloat {
                    abs(color.redComponent - other.redComponent) + abs(color.greenComponent - other.greenComponent)
                        + abs(color.blueComponent - other.blueComponent)
                }
                return distance(to: highlight) < distance(to: background)
            }
        }
        let plain = [false, false, false, false, false]
        let outlined = [true, true, false, true, true]
        let selected = [true, true, true, true, true]
        let inset = [true, false, true, false, true]
        XCTAssertEqual(try stripe(folder), outlined, "未选中目录")
        XCTAssertEqual(try stripe(folder, leading: true), [true, true, false, false], "目录边框避开展开箭头")
        try checkDisclosureGaps(folder, innerEdge: 6)
        XCTAssertEqual(try stripe(a), selected, "原选区")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(window.menuItems["打开文件夹"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(try stripe(folder), plain, "取消目录菜单")
        XCUIElement.perform(withKeyModifiers: .control) { b.click() }
        XCTAssertTrue(window.menuItems["重命名…"].waitForExistence(timeout: 3))
        XCTAssertEqual(try stripe(b), outlined, "Control 单击文件")
        XCTAssertEqual(try stripe(b, leading: true), [false, false, false, false], "纯文件保留原边距")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(a.isSelected)
        folder.click()
        folder.rightClick()
        XCTAssertTrue(window.menuItems["打开文件夹"].waitForExistence(timeout: 3))
        XCTAssertEqual(try stripe(folder), inset, "已选中目录")
        try checkDisclosureGaps(folder, innerEdge: 5)
        let leadingInset = [true, false, false, true]
        XCTAssertEqual(try stripe(folder, leading: true), leadingInset, "选中底色包住展开箭头")
        app.typeKey(.escape, modifierFlags: [])
        XCUIElement.perform(withKeyModifiers: .command) {
            a.click()
            c.click()
        }
        c.rightClick()
        XCTAssertTrue(window.menuItems["已选择 3 项"].waitForExistence(timeout: 3))
        XCTAssertEqual(try stripe(folder), [true, false, true, true, true], "连续选区首行")
        XCTAssertEqual(try stripe(a), [true, true, true, false, true], "连续选区尾行")
        XCTAssertEqual(try stripe(folder, leading: true), leadingInset, "混选目录左边缘")
        XCTAssertEqual(try stripe(a, leading: true), leadingInset, "混选文件左边缘")
        XCTAssertEqual(try stripe(b), plain, "选区之间")
        XCTAssertEqual(try stripe(c), inset, "独立选中行")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(window.menuItems["已选择 3 项"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(try stripe(c), selected, "取消多选菜单")
        XCTAssertTrue(folder.isSelected && a.isSelected && c.isSelected && !b.isSelected)

        rows.descendants(matching: .any)["fileDisclosure.0-Folder"].firstMatch.click()
        let child = rows.containing(.staticText, identifier: "Child.txt").firstMatch
        XCTAssertTrue(child.waitForExistence(timeout: 4))
        child.rightClick()
        XCTAssertTrue(window.menuItems["重命名…"].waitForExistence(timeout: 3))
        XCTAssertEqual(try stripe(child), outlined, "展开目录中的文件")
        XCTAssertEqual(try stripe(folder), selected, "选区外右键保留原多选")
        app.typeKey(.escape, modifierFlags: [])

        for target in [a, folder] {
            target.click()
            folder.rightClick()
            XCTAssertTrue(window.menuItems["打开文件夹"].waitForExistence(timeout: 3))
            try checkDisclosureGaps(folder, innerEdge: folder.isSelected ? 5 : 6)
            app.typeKey(.escape, modifierFlags: [])
        }
    }

    func testDirectoryMenuOpensNewTabAndRightPaneWithoutReplacingSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["One", "Two"] {
            let folder = fixture.directory.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appending(path: name + ".txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let one = rows.containing(.staticText, identifier: "One").firstMatch
        let two = rows.staticTexts["Two"]
        XCTAssertTrue(one.waitForExistence(timeout: 8))
        one.click()
        two.rightClick()
        window.menuItems["在新标签页中打开"].click()
        XCTAssertTrue(rows.staticTexts["Two.txt"].waitForExistence(timeout: 5))
        XCTAssertFalse(one.exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(one.waitForExistence(timeout: 4))
        XCTAssertTrue(one.isSelected)
        two.rightClick()
        window.menuItems["在新面板中打开"].click()
        let right = rows.staticTexts["Two.txt"]
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        XCTAssertTrue(one.isSelected)
        XCTAssertGreaterThan(right.frame.minX, one.frame.midX)
        one.rightClick()
        window.menuItems["在新标签页中打开"].click()
        XCTAssertTrue(rows.staticTexts["One.txt"].waitForExistence(timeout: 5))
        XCTAssertTrue(right.exists)
        XCTAssertFalse(two.exists)
    }

    func testModifiedDirectoryClicksOpenOneTabAndKeepTheOriginalSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Inside.txt"))
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.outlineRows
        let keep = rows.containing(.staticText, identifier: "Keep.txt").firstMatch
        let directory = rows.staticTexts["Folder"]
        XCTAssertTrue(keep.waitForExistence(timeout: 8))
        keep.click()
        for flags: XCUIElement.KeyModifierFlags in [.command, [.command, .shift]] {
            XCUIElement.perform(withKeyModifiers: flags) { directory.click() }
            XCTAssertTrue(rows.staticTexts["Inside.txt"].waitForExistence(timeout: 5), window.debugDescription)
            XCTAssertFalse(keep.exists)
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(directory.waitForExistence(timeout: 4))
            XCTAssertTrue(keep.isSelected)
            XCTAssertEqual(rows.matching(NSPredicate(format: "selected == YES")).count, 1)
        }

        app.typeKey("1", modifierFlags: .command)
        let tile = window.buttons["gridItem.Folder"]
        XCTAssertTrue(tile.waitForExistence(timeout: 4))
        XCUIElement.perform(withKeyModifiers: .command) { tile.click() }
        XCTAssertTrue(rows.staticTexts["Inside.txt"].waitForExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(tile.waitForExistence(timeout: 4))
        XCTAssertTrue(window.buttons["gridItem.Keep.txt"].isSelected)
    }

    func testDirectoryShortcutHintsAndExecution() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "Inside.txt"))
        try fixture.start()
        let json = """
        {"version":1,"values":{"input.shortcuts":{"removed":[],"added":[
          {"action":"openDirectoryTab","scope":"directory","keys":"⌥⌘T"},
          {"action":"openDirectoryPane","scope":"directory","keys":"⌥⌘J"}]}}}
        """
        try Data(json.utf8).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folderRow = window.outlineRows.staticTexts["Folder"]
        let inside = window.outlineRows.staticTexts["Inside.txt"]
        XCTAssertTrue(folderRow.waitForExistence(timeout: 8))
        folderRow.click()
        folderRow.rightClick()
        try checkHint(window.menuItems["在新标签页中打开"], shown: true)
        try checkHint(window.menuItems["在新面板中打开"], shown: true)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("t", modifierFlags: [.option, .command])
        XCTAssertTrue(inside.waitForExistence(timeout: 5))
        XCTAssertFalse(folderRow.exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(folderRow.waitForExistence(timeout: 4))
        app.typeKey("j", modifierFlags: [.option, .command])
        XCTAssertTrue(inside.waitForExistence(timeout: 5))
        XCTAssertTrue(folderRow.exists)
    }

    func testShortcutHintsFollowTheKeyboardTarget() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Selected.txt", "Other.txt"] {
            try Data(name.utf8).write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let selected = window.outlineRows.staticTexts["Selected.txt"]
        let other = window.outlineRows.staticTexts["Other.txt"]
        let rename = window.menuItems["重命名…"]
        let preview = window.menuItems["快速查看"]
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        selected.click()
        other.rightClick()
        try checkHint(rename, shown: false)
        try checkHint(preview, shown: false)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rename.waitForNonExistence(timeout: 3))

        selected.rightClick()
        try checkHint(rename, shown: true)
        try checkHint(preview, shown: true)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rename.waitForNonExistence(timeout: 3))
        app.typeKey(.F2, modifierFlags: [])
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertEqual(field.value as? String, "Selected.txt")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        selected.click()
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(app.windows["Quick Look"].staticTexts["Selected.txt"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
    }

    func testLocationTabShortcutMatchesTheActiveTab() throws {
        let app = launchFolio()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let tabs = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 6))
        let original = tabs.firstMatch.identifier
        app.typeKey("t", modifierFlags: .command)
        let active = tabs.element(boundBy: 1)
        XCTAssertTrue(active.waitForExistence(timeout: 4))
        let close = app.menuItems["关闭标签页"].firstMatch
        window.buttons[original].rightClick()
        try checkHint(close, shown: false)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        active.rightClick()
        try checkHint(close, shown: true)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(active.waitForNonExistence(timeout: 4))
        XCTAssertEqual(tabs.firstMatch.identifier, original)
    }

    func testRenameShowsAndRunsTheCompleteChord() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Note.txt"))
        try fixture.start()
        let json = """
        {"version":1,"values":{"input.shortcuts":{
          "removed":[{"action":"rename","scope":"browser","keys":"↩"}],
          "added":[{"action":"rename","scope":"file","keys":"⌥⌘J R"}]},
          "input.chordTimeoutMilliseconds":3000}}
        """
        try Data(json.utf8).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let note = window.outlineRows.staticTexts["Note.txt"]
        XCTAssertTrue(note.waitForExistence(timeout: 8))
        note.click()
        note.rightClick()
        let chord = window.menuItems["重命名…（⌥⌘J R）"]
        XCTAssertTrue(chord.waitForExistence(timeout: 4), window.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(chord.waitForNonExistence(timeout: 3))

        app.typeKey(",", modifierFlags: .command)
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.selectSettingsPage("右键菜单")
        settings.checkBoxes["menus.showShortcuts"].click()
        settings.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
        note.click()
        note.rightClick()
        let rename = window.menuItems["重命名…"]
        try checkHint(rename, shown: false)
        try checkHint(window.menuItems["快速查看"], shown: false)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(rename.waitForNonExistence(timeout: 3))
        app.typeKey("j", modifierFlags: [.option, .command])
        app.typeKey("r", modifierFlags: [])
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertEqual(field.value as? String, "Note.txt")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testRightClickAfterTagFilterTargetsTheVisibleRow() {
        continueAfterFailure = false
        let app = launchFolio()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let report = window.outlineRows.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(report.exists)

        app.typeKey("p", modifierFlags: [.command, .shift])
        let query = app.textFields["commandQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        query.typeText("#delivery")
        let tag = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交付")).firstMatch
        XCTAssertTrue(tag.waitForExistence(timeout: 3))
        query.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.descendants(matching: .any)["tagNavigationBar"].waitForExistence(timeout: 3))
        XCTAssertTrue(notes.waitForNonExistence(timeout: 3))
        XCTAssertTrue(report.exists)
        report.rightClick()
        XCTAssertTrue(window.menuItems["Report.pdf"].waitForExistence(timeout: 3), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testOpenWithShowsDefaultApplicationWithoutChangingSelection() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let url = fixture.directory.appending(path: "Example.txt")
        try Data().write(to: url)
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let selected = window.outlineRows.containing(.staticText, identifier: "Keep.txt").firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        selected.click()
        window.outlineRows.staticTexts["Example.txt"].rightClick()
        window.menuItems["打开方式"].hover()
        let preferred = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: url))
        let label = preferred.deletingPathExtension().lastPathComponent + "（默认）"
        XCTAssertTrue(window.menuItems[label].waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertTrue(window.menuItems["其他应用…"].exists)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(selected.isSelected)
    }

    func testClickOutsideSelectionCancelAndOpenFolderThenCreate() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let file = window.outlineRows.containing(.staticText, identifier: "Keep.txt").firstMatch
        let directory = window.outlineRows.staticTexts["Artwork"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.click()
        directory.rightClick()
        captureWindow(window, named: "T087 右键未选中的目录")
        let open = window.menuItems["打开文件夹"]
        XCTAssertTrue(open.waitForExistence(timeout: 3), app.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(file.isSelected)
        app.typeText("keep")
        XCTAssertTrue(window.staticTexts["filterQuery"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(directory.waitForExistence(timeout: 4))
        directory.rightClick()
        open.click()
        let empty = window.staticTexts["此文件夹为空"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        empty.rightClick()
        captureWindow(window, named: "T087 空文件夹新建")
        window.menuItems["新建文件夹…"].click()
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("Design")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.outlineRows.staticTexts["Design"].waitForExistence(timeout: 5))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "Design").path))
    }

    func testFileMultipleSelectionAndBlankArea() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["One.jpg", "Two.zip"] {
            try Data().write(to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let one = window.outlineRows.staticTexts["One.jpg"]
        let two = window.outlineRows.staticTexts["Two.zip"]
        XCTAssertTrue(one.waitForExistence(timeout: 8))
        one.click()
        XCUIElement.perform(withKeyModifiers: .option) {
            two.rightClick()
            captureWindow(window, named: "T087 Option 替代为复制完整路径")
            window.menuItems["复制完整路径"].click()
        }
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "One.jpg").firstMatch.isSelected)
        two.rightClick()
        XCTAssertFalse(window.menuItems["刷新"].exists)
        captureWindow(window, named: "T087 单个压缩包")
        window.menuItems["重命名…"].click()
        let field = app.textFields["itemName"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "Two.zip")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        two.click()
        XCUIElement.perform(withKeyModifiers: .command) { one.click() }
        XCUIElement.perform(withKeyModifiers: .command) { two.rightClick() }
        captureWindow(window, named: "T087 选区内右键")
        XCTAssertFalse(window.menuItems["重命名…"].isEnabled)
        XCTAssertTrue(window.menuItems["已选择 2 项"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == YES")).count, 2)
        two.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 80)).rightClick()
        captureWindow(window, named: "T087 列表空白区域")
        window.menuItems["新建文件…"].click()
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == YES")).count, 2)
        two.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 80)).rightClick()
        let refresh = window.menuItems["刷新"]
        try checkHint(refresh, shown: true)
        refresh.click()
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 3))
        XCTAssertEqual(window.outlineRows.matching(NSPredicate(format: "selected == YES")).count, 2)
    }
}
