import XCTest

@MainActor
final class AddressInputUITests: XCTestCase {
    func testKeyboardCompletionRestoresListFocusForQuickLook() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.directory.appending(path: "Design Drafts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("Keyboard preview".utf8).write(to: folder.appending(path: "Letter.txt"))
        try fixture.start()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleKeyboardUIMode", "3"]
        app.launchEnvironment["FOLIO_TEST_DATA_DIR"] = fixture.data.path
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let field = window.textFields["pathEditor"]
        XCTAssertTrue(window.outlineRows.staticTexts["Design Drafts"].waitForExistence(timeout: 8))
        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("$PWD/Design D")
        XCTAssertTrue(window.buttons["completePath.Design Drafts"].waitForExistence(timeout: 5))
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertEqual(field.value as? String, folder.path + "/")
        app.typeKey(.return, modifierFlags: [])
        let letter = window.outlineRows.containing(.staticText, identifier: "Letter.txt").firstMatch
        XCTAssertTrue(letter.waitForExistence(timeout: 5))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(letter.wait(for: \.isSelected, toEqual: true, timeout: 3), window.debugDescription)
        captureWindow(window, named: "T082 补全回车后方向键选中文件")
        app.typeKey(.space, modifierFlags: [])
        let panel = app.windows["Quick Look"]
        XCTAssertTrue(panel.staticTexts["Letter.txt"].waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(panel, named: "T082 空格直接快速查看")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    }

    func testShortcutEditsOnlyActivePaneAndEscapeReturnsFocus() {
        let app = launchFolio(arguments: ["-AppleKeyboardUIMode", "3", "-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        if !window.waitForExistence(timeout: 2) {
            app.typeKey("n", modifierFlags: .command)
        }
        XCTAssertTrue(window.staticTexts["Notes.md"].waitForExistence(timeout: 5), app.debugDescription)
        resizeWindow(window, toWidth: 720)
        app.typeKey("d", modifierFlags: [.control, .shift, .command])
        let source = window.outlines["源面板文件列表"]
        let target = window.outlines["目标面板文件列表"]
        XCTAssertTrue(target.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(source.frame.minX, target.frame.minX)
        app.typeKey("l", modifierFlags: .command)
        let field = window.textFields["pathEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertFalse(window.toolbars.textFields["pathEditor"].exists)
        XCTAssertGreaterThan(field.frame.minX, target.frame.maxX)
        XCTAssertLessThan(field.frame.maxY, source.frame.minY)
        XCTAssertEqual(window.buttons.matching(identifier: "editPath").count, 1)
        XCTAssertEqual(window.textFields.matching(identifier: "pathEditor").count, 1)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(source.outlineRows.firstMatch.wait(for: \.isSelected, toEqual: true, timeout: 3))
        XCTAssertFalse(target.outlineRows.firstMatch.isSelected)
        captureWindow(window, named: "T082 取消地址编辑后右栏获得焦点")
    }

    func testCompleteFolderThenCancelAndRejectInvalidPathsWithoutBranchingHistory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Design Drafts")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try Data().write(to: child.appending(path: "Inside.txt"))
        try Data().write(to: fixture.directory.appending(path: "Design Document"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let edit = window.buttons["editPath"]
        let field = window.textFields["pathEditor"]
        let back = window.buttons["goBack"]
        let forward = window.buttons["goForward"]
        let folder = window.outlineRows.staticTexts["Design Drafts"]
        let inside = window.outlineRows.staticTexts["Inside.txt"]
        XCTAssertTrue(folder.waitForExistence(timeout: 8))

        func enter(_ text: String) {
            edit.click()
            XCTAssertTrue(field.waitForExistence(timeout: 3))
            app.typeKey("a", modifierFlags: .command)
            field.typeText(text)
        }

        enter("$PWD/Design D")
        let match = window.buttons["completePath.Design Drafts"]
        XCTAssertTrue(match.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertGreaterThanOrEqual(match.frame.minY, field.frame.maxY)
        XCTAssertFalse(window.buttons["completePath.Design Document"].exists)
        captureWindow(window, named: "T082 补全带空格目录")
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertEqual(field.value as? String, child.path + "/")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(inside.waitForExistence(timeout: 5), window.debugDescription)
        back.click()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        XCTAssertFalse(back.isEnabled)

        enter("$PWD/Design")
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        match.click()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        XCTAssertTrue(forward.isEnabled)
        XCTAssertFalse(back.isEnabled)

        enter("> delete")
        XCTAssertFalse(window.buttons["submitPath"].isEnabled)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.exists)
        window.buttons["cancelPath"].click()
        enter("$PWD/Missing")
        window.buttons["submitPath"].click()
        XCTAssertTrue(window.buttons["retryDirectoryLoad"].waitForExistence(timeout: 5))
        XCTAssertTrue(folder.exists)
        XCTAssertFalse(back.isEnabled)
        XCTAssertTrue(forward.isEnabled)
        captureWindow(window, named: "T082 无效目录保留前进历史")
        forward.click()
        XCTAssertTrue(inside.waitForExistence(timeout: 5))
        XCTAssertFalse(forward.isEnabled)
        captureWindow(window, named: "T082 前进回到补全目录")
    }

    private func siblingArrow(in window: XCUIElement, before folder: URL) -> XCUIElement {
        let id = "pathSiblings.\(Data(folder.path.utf8).base64EncodedString())"
        return window.buttons.matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    func testLiveAncestorSiblingOpensSelectedFolderAndBackRestoresFullPath() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let left = fixture.directory.appending(path: "Left")
        let right = fixture.directory.appending(path: "Right")
        let only = left.appending(path: "Only")
        let leaf = only.appending(path: "Leaf")
        for folder in [leaf, only.appending(path: "Peer"), right.appending(path: "Only/Leaf")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data().write(to: leaf.appending(path: "Original.txt"))
        try Data().write(to: right.appending(path: "Target.txt"))
        try Data().write(to: fixture.directory.appending(path: "File.txt"))
        try fixture.start(initialDirectory: leaf)
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let path = window.buttons["editPath"]
        let original = window.outlineRows.staticTexts["Original.txt"]
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        resizeWindow(window, toWidth: 900)
        defer { resizeWindow(window, toWidth: 720) }

        siblingArrow(in: window, before: only).click()
        XCTAssertTrue(app.popovers.staticTexts["没有同级目录"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.popovers.firstMatch.waitForNonExistence(timeout: 3))
        window.buttons["pathSiblings"].click()
        XCTAssertTrue(app.popovers.buttons["Peer"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.popovers.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(path.value as? String, leaf.path)
        XCTAssertFalse(window.buttons["goBack"].isEnabled)

        siblingArrow(in: window, before: left).click()
        let target = app.popovers.buttons["Right"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertEqual(app.popovers.count, 1)
        for name in ["Left", "File.txt", "Peer"] {
            XCTAssertFalse(app.popovers.buttons[name].exists)
        }
        target.click()
        XCTAssertTrue(window.outlineRows.staticTexts["Target.txt"].waitForExistence(timeout: 5))
        XCTAssertEqual(path.value as? String, right.path)
        XCTAssertTrue(app.popovers.firstMatch.waitForNonExistence(timeout: 3))
        window.buttons["goBack"].click()
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        XCTAssertEqual(path.value as? String, leaf.path)
    }

    func testSiblingPanelKeepsItsSizeAndOnlyReusesAnUnchangedDirectory() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let current = fixture.directory.appending(path: "Current")
        let peer = fixture.directory.appending(path: "Peer")
        for directory in [current, peer] {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        try Data().write(to: current.appending(path: "Here.txt"))
        try fixture.start(initialDirectory: current)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.outlineRows.staticTexts["Here.txt"].waitForExistence(timeout: 8))
        let arrow = window.buttons["pathSiblings"]
        let panel = app.popovers.firstMatch
        let original = app.popovers.buttons["Peer"]
        var loadingHeight: CGFloat = 0
        try fixture.withDirectoryReadsPaused {
            arrow.click()
            XCTAssertTrue(panel.waitForExistence(timeout: 5))
            XCTAssertFalse(original.exists)
            loadingHeight = panel.frame.height
            XCTAssertGreaterThan(loadingHeight, 0)
        }
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        XCTAssertEqual(panel.frame.height, loadingHeight, accuracy: 1)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))

        // A cache hit does not need another enumeration, even when reads are paused.
        try fixture.withDirectoryReadsPaused {
            arrow.click()
            XCTAssertTrue(original.waitForExistence(timeout: 5))
            XCTAssertEqual(panel.frame.height, loadingHeight, accuracy: 1)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        }
        try files.moveItem(at: peer, to: fixture.directory.appending(path: "Changed"))
        for index in 0..<140 {
            try files.createDirectory(at: fixture.directory.appending(path: "Folder \(index)"), withIntermediateDirectories: false)
        }
        try fixture.withDirectoryReadsPaused {
            arrow.click()
            XCTAssertTrue(panel.waitForExistence(timeout: 5))
            XCTAssertFalse(original.exists)
            XCTAssertEqual(panel.frame.height, loadingHeight, accuracy: 1)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        }
        arrow.click()
        XCTAssertTrue(app.popovers.buttons["Changed"].waitForExistence(timeout: 5))
        XCTAssertFalse(original.exists)
        XCTAssertEqual(panel.frame.height, loadingHeight, accuracy: 1)
    }

    func testUnreadableAncestorKeepsLocationAndReopeningRetries() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let parent = fixture.directory.appending(path: "Parent")
        let current = parent.appending(path: "Child")
        try files.createDirectory(at: current, withIntermediateDirectories: true)
        try files.createDirectory(at: fixture.directory.appending(path: "Other"), withIntermediateDirectories: false)
        try Data().write(to: current.appending(path: "Here.txt"))
        try fixture.start(initialDirectory: current)
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let original = window.outlineRows.staticTexts["Here.txt"]
        XCTAssertTrue(original.waitForExistence(timeout: 8))

        // Allow traversal to the current folder but deny listing its grandparent.
        try files.setAttributes([.posixPermissions: 0o100], ofItemAtPath: fixture.directory.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.directory.path) }
        let arrow = siblingArrow(in: window, before: parent)
        arrow.click()
        let denied = app.popovers.staticTexts.matching(NSPredicate(format: "value CONTAINS '无权访问'")).firstMatch
        XCTAssertTrue(denied.waitForExistence(timeout: 5), app.popovers.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.popovers.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertTrue(original.exists)
        XCTAssertEqual(window.buttons["editPath"].value as? String, current.path)
        XCTAssertFalse(window.buttons["goBack"].isEnabled)

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.directory.path)
        arrow.click()
        XCTAssertTrue(app.popovers.buttons["Other"].waitForExistence(timeout: 5))
        XCTAssertFalse(denied.exists)
    }

    func testLiveSiblingAndCopyAncestorPath() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        for name in ["Left", "Right"] {
            let directory = fixture.directory.appending(path: name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data().write(to: directory.appending(path: "\(name).txt"))
        }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let left = window.outlineRows.staticTexts["Left"]
        XCTAssertTrue(left.waitForExistence(timeout: 8))
        left.doubleClick()
        XCTAssertTrue(window.outlineRows.staticTexts["Left.txt"].waitForExistence(timeout: 5))
        window.buttons["pathSiblings"].click()
        let right = app.popovers.buttons["Right"]
        XCTAssertTrue(right.waitForExistence(timeout: 5), app.debugDescription)
        captureWindow(window, named: "T082 同级目录")
        right.click()
        XCTAssertTrue(window.outlineRows.staticTexts["Right.txt"].waitForExistence(timeout: 5))
        let parentID = Data(fixture.directory.path.utf8).base64EncodedString()
        let parent = window.buttons.matching(NSPredicate(format: "identifier == %@", "breadcrumb.\(parentID)"))
        let center = parent.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.rightClick()
        captureWindow(window, named: "T082 复制路径菜单")
        // The macOS contextual menu lives outside the app's AX tree. Its
        // second row is just below the invocation point in this fixture.
        center.withOffset(CGVector(dx: 38, dy: 35)).click()
        XCTAssertTrue(window.buttons["editPath"].wait(for: \.isHittable, toEqual: true, timeout: 3))
        window.buttons["editPath"].click()
        let field = window.textFields["pathEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("v", modifierFlags: .command)
        XCTAssertEqual(field.value as? String, fixture.directory.path)
        captureWindow(window, named: "T082 粘贴祖先路径后尚未提交")
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["goBack"].click()
        XCTAssertTrue(window.outlineRows.staticTexts["Left.txt"].waitForExistence(timeout: 5))
    }
}
