import XCTest

final class BrowserAccessibilityUITests: XCTestCase {
    @MainActor
    func testKeyboardSplitSwitchFilterPreviewAndReturn() {
        let app = launchFolio(arguments: ["-FolioTestDarkContrast"])
        let window = app.windows.firstMatch
        XCTAssertTrue(window.staticTexts["Notes.md"].waitForExistence(timeout: 5))
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey("d", modifierFlags: [.control, .shift, .command])
        let marker = window.descendants(matching: .any)["activePaneMarker"]
        XCTAssertTrue(marker.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertEqual(marker.label, "当前浏览面板：右栏")
        app.typeText("pho")
        let query = window.staticTexts["filterQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertEqual(query.value as? String, "pho")
        app.typeKey(.downArrow, modifierFlags: [])
        captureWindow(window, named: "T028 深色高对比度下的选区与右栏焦点")
        let source = window.outlines["源面板文件列表"]
        let target = window.outlines["目标面板文件列表"]
        XCTAssertGreaterThan(source.frame.minX, target.frame.minX)
        XCTAssertTrue(source.outlineRows.firstMatch.isSelected)
        XCTAssertTrue(target.outlineRows.firstMatch.isSelected)
        XCTAssertTrue(window.toolbars.descendants(matching: .any)["viewOptions"].isHittable)
        XCTAssertEqual(window.buttons["toggleQuickFind"].label, "即时过滤")
        XCTAssertEqual(window.buttons.matching(identifier: "清除").count, 1)
        app.typeKey(.space, modifierFlags: [])
        let title = app.staticTexts["previewTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Photo 2.jpg")
        for name in ["上一项", "下一项", "关闭预览"] {
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", name)).count, 1)
            XCTAssertFalse(app.staticTexts[name].exists)
        }
        captureWindow(window, named: "T028 键盘打开右栏预览")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
        XCTAssertTrue(query.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(query.waitForNonExistence(timeout: 3))
        app.typeKey("]", modifierFlags: [.command, .option])
        XCTAssertEqual(marker.label, "当前浏览面板：左栏")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(title.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertEqual(title.value as? String, "Notes.md")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
        XCTAssertLessThan(source.frame.minX, target.frame.minX)
        captureWindow(window, named: "T028 返回左栏原选区")
    }

    @MainActor
    func testRestoreRightListFocusWhenReturningToSplitSpace() {
        let app = launchFolio(location: "album", arguments: ["--test-workspaces"])
        let window = app.windows.firstMatch
        let split = window.buttons["toggleSplitPane"]
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        window.buttons["sidebar.root"].click()
        split.click()
        let photo = window.staticTexts["旅行照片.jpg"]
        XCTAssertTrue(photo.waitForExistence(timeout: 3))
        photo.click()
        let title = app.staticTexts["previewTitle"]
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(title.waitForExistence(timeout: 3), window.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
        createSpace("Studio", in: app)
        returnToDefaultSpace(in: window)
        XCTAssertTrue(window.staticTexts["paneTarget"].waitForExistence(timeout: 3))
        let role = window.menuButtons["paneDirection"]
        XCTAssertEqual(role.title, "源面板")
        XCTAssertEqual(role.value as? String, "/设计项目/画册")
        XCTAssertEqual(window.staticTexts["paneTarget"].label, "目标面板")
        XCTAssertEqual(window.staticTexts["paneTarget"].value as? String, "/示例文件")
        let paths = window.buttons.matching(identifier: "editPath").allElementsBoundByIndex
        XCTAssertEqual(paths.sorted { $0.frame.midX < $1.frame.midX }.compactMap { $0.value as? String },
                       ["/示例文件", "/设计项目/画册"])
        captureWindow(window, named: "T028 工作空间恢复到右栏旅行照片")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(title.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertEqual(title.value as? String, "旅行照片.jpg")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
    }

    @MainActor
    func testActivatingOtherPaneThroughItsPathEditorDoesNotRedirectText() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.buttons["toggleSplitPane"].waitForExistence(timeout: 5))
        app.typeKey("d", modifierFlags: [.control, .shift, .command])
        let marker = window.descendants(matching: .any)["activePaneMarker"]
        XCTAssertTrue(marker.waitForExistence(timeout: 3), window.debugDescription)
        let editors = window.buttons.matching(identifier: "editPath").allElementsBoundByIndex
        XCTAssertEqual(editors.count, 2)
        let left = editors.min { $0.frame.midX < $1.frame.midX }
        XCTAssertTrue(left?.isHittable == true)
        left?.click()
        let field = window.textFields["pathEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 3), window.debugDescription)
        app.typeText("abc")
        XCTAssertEqual(field.value as? String, "abc", window.debugDescription)
        XCTAssertFalse(window.staticTexts["filterQuery"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertEqual(marker.label, "当前浏览面板：左栏")
    }
}
