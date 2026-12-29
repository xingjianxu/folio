import XCTest

final class WorkspaceAcceptanceUITests: XCTestCase {
    @MainActor
    func testTaskRestoresBothSelectionsAndKeyboardPreviewInFilteredLocation() throws {
        let app = launchFolio(location: "album", arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        defer { resizeWindow(window, toWidth: 720) }
        XCTAssertTrue(window.buttons["sidebar.root"].waitForExistence(timeout: 5))
        // A previous cross-window transfer can leave this window at the right edge.
        app.menuBars.menuBarItems["测试窗口宽度"].click()
        app.menuItems["并排放置两个窗口"].click()
        resizeWindow(window, toWidth: 900)
        window.buttons["sidebar.root"].click()
        window.outlineRows.staticTexts["Report.pdf"].click()
        window.buttons["toggleSplitPane"].click()
        window.buttons["sidebar.pages"].click()
        let pages = window.outlineRows.staticTexts["内页草稿.pdf"]
        pages.click()

        let addButtons = window.buttons.matching(identifier: "newLocationTab").allElementsBoundByIndex
        let addRight = try XCTUnwrap(addButtons.max { $0.frame.midX < $1.frame.midX })
        addRight.click()
        let locations = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'locationTab.' AND NOT identifier BEGINSWITH 'locationTab.close.'"
        ))
        XCTAssertEqual(locations.count, 3)
        let albumID = locations.element(boundBy: 2).identifier
        locations.element(boundBy: 1).click()
        XCTAssertTrue(pages.waitForExistence(timeout: 3))
        XCTAssertTrue(window.outlineRows.containing(.staticText, identifier: "内页草稿.pdf").firstMatch.isSelected)
        window.buttons[albumID].click()
        let project = window.outlineRows.staticTexts["Project.pdf"]
        project.click()
        app.typeText("lxzp")
        XCTAssertTrue(project.waitForNonExistence(timeout: 3))
        window.outlineRows.staticTexts["旅行照片.jpg"].click()

        func previewAndReturn() {
            app.typeKey(.space, modifierFlags: [])
            let title = app.staticTexts["previewTitle"]
            XCTAssertTrue(title.waitForExistence(timeout: 3), window.debugDescription)
            XCTAssertEqual(title.value as? String, "旅行照片.jpg")
            captureWindow(window, named: "T029 画册中预览拼音匹配项")
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(title.waitForNonExistence(timeout: 3))
            XCTAssertEqual(window.staticTexts["filterQuery"].value as? String, "lxzp")
        }

        previewAndReturn()
        window.buttons["newTaskTab"].click()
        expandTaskTabs(in: window)
        window.buttons["sidebar.cover"].click()
        window.outlineRows.staticTexts["封面草稿.pdf"].click()
        XCTAssertFalse(window.staticTexts["filterQuery"].exists)
        XCTAssertFalse(window.staticTexts["paneTarget"].exists)
        let tasks = window.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'taskTab.' AND NOT identifier BEGINSWITH 'taskTab.close.'"
        ))
        XCTAssertEqual(tasks.count, 2)
        tasks.firstMatch.click()
        let target = window.staticTexts["paneTarget"]
        XCTAssertTrue(target.waitForExistence(timeout: 3))
        XCTAssertEqual(target.value as? String, "/示例文件")
        XCTAssertEqual(window.menuButtons["paneDirection"].value as? String, "/设计项目/画册")
        XCTAssertEqual(window.buttons[albumID].value as? String, "已选中")
        XCTAssertEqual(window.staticTexts["filterQuery"].value as? String, "lxzp")
        let left = window.outlines["目标面板文件列表"]
        let right = window.outlines["源面板文件列表"]
        XCTAssertLessThan(left.frame.minX, right.frame.minX)
        XCTAssertTrue(left.outlineRows.containing(.staticText, identifier: "Report.pdf").firstMatch.isSelected)
        XCTAssertEqual(right.outlineRows.count, 1)
        XCTAssertTrue(right.outlineRows.firstMatch.isSelected)
        XCTAssertTrue(right.staticTexts["旅行照片.jpg"].exists)
        captureWindow(window, named: "T029 返回任务后双栏选区与右栏过滤")
        // No click in either file list after switching tasks. Space must reach the restored row.
        previewAndReturn()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(project.waitForExistence(timeout: 3))
        XCTAssertTrue(right.outlineRows.containing(.staticText, identifier: "Project.pdf").firstMatch.isSelected)
    }

    @MainActor
    func testMenuSortFollowsActivePaneAfterInspectorDismissalAndWindowResize() {
        let app = launchFolio(location: "album", arguments: ["-FolioTestWindowSizes", "-FolioTestDarkContrast"])
        let window = app.windows.firstMatch
        defer { resizeWindow(window, toWidth: 720) }
        XCTAssertTrue(window.buttons["sidebar.root"].waitForExistence(timeout: 5))
        resizeWindow(window, toWidth: 900)
        window.buttons["sidebar.root"].click()
        let rows = window.outlineRows
        let report = rows.staticTexts["Report.pdf"]
        report.click()
        window.buttons["toggleSplitPane"].click()
        rows.staticTexts["旅行照片.jpg"].click()
        let toggle = window.buttons["toggleInspector"]
        let inspector = window.descendants(matching: .any)["inspectorName"]

        func reverseFromMenu() {
            app.menuBars.menuBarItems["View"].click()
            app.menuBars.menuItems["反转名称排序"].click()
        }

        // The relative order of Chinese and Latin names depends on the system locale.
        var projectFirst: Bool {
            rows.staticTexts["Project.pdf"].frame.midY < rows.staticTexts["旅行照片.jpg"].frame.midY
        }
        let originalOrder = projectFirst
        XCTAssertLessThan(rows.staticTexts["Notes.md"].frame.midY, report.frame.midY)
        toggle.click()
        XCTAssertTrue(inspector.waitForExistence(timeout: 3))
        XCTAssertEqual(inspector.label, "名称，旅行照片.jpg")
        toggle.click()
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 3))
        reverseFromMenu()
        XCTAssertNotEqual(projectFirst, originalOrder)
        XCTAssertLessThan(rows.staticTexts["Notes.md"].frame.midY, report.frame.midY)
        captureWindow(window, named: "T029 深色关闭检查器后仅右栏反序")

        report.click()
        toggle.click()
        XCTAssertTrue(inspector.waitForExistence(timeout: 3))
        XCTAssertEqual(inspector.label, "名称，Report.pdf")
        resizeWindow(window, toWidth: 720)
        XCTAssertEqual(window.frame.height, 480, accuracy: 2)
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 3))
        reverseFromMenu()
        XCTAssertGreaterThan(rows.staticTexts["Notes.md"].frame.midY, report.frame.midY)
        XCTAssertNotEqual(projectFirst, originalOrder)
        XCTAssertEqual(window.menuButtons["paneDirection"].value as? String, "/示例文件")
        XCTAssertEqual(window.staticTexts["paneTarget"].value as? String, "/设计项目/画册")
        captureWindow(window, named: "T029 深色自动收起检查器后仅左栏反序")

        resizeWindow(window, toWidth: 900)
        XCTAssertTrue(inspector.waitForExistence(timeout: 3))
        XCTAssertEqual(inspector.label, "名称，Report.pdf")
        XCTAssertTrue(rows.containing(.staticText, identifier: "Report.pdf").firstMatch.isSelected)
        XCTAssertTrue(rows.containing(.staticText, identifier: "旅行照片.jpg").firstMatch.isSelected)
        XCTAssertGreaterThan(rows.staticTexts["Notes.md"].frame.midY, report.frame.midY)
        XCTAssertNotEqual(projectFirst, originalOrder)
        captureWindow(window, named: "T029 深色恢复检查器与两栏选区")
    }
}
