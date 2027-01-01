import XCTest

final class SortGroupUITests: XCTestCase {
    @MainActor
    func testSortPriorityGroupingNullCollapseAndGroupSelection() {
        let app = launchFolio(arguments: ["--test-sort-group-items"])
        let window = app.windows.firstMatch

        let readme = window.staticTexts["README"]
        let clip = window.staticTexts["Clip.mov"]
        let notes = window.staticTexts["Notes.md"]
        let photoTen = window.staticTexts["Photo 10.jpg"]
        XCTAssertTrue(readme.waitForExistence(timeout: 5))
        XCTAssertTrue(clip.exists)
        XCTAssertTrue(notes.exists)
        XCTAssertTrue(photoTen.exists)

        let panelButton = window.buttons["sortGroupButton"]
        XCTAssertTrue(panelButton.waitForExistence(timeout: 3))
        panelButton.click()
        let panel = window.descendants(matching: .any)["sortGroupPanel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 3))

        // Add a second sort key (size) and move it up to primary priority.
        let addSort = window.menuButtons["addSortKeyMenu"]
        XCTAssertTrue(addSort.waitForExistence(timeout: 3))
        addSort.click()
        XCTAssertFalse(app.menuItems["手动顺序"].exists)
        app.menuItems["大小"].click()

        let moveUp = window.buttons["sortKeyUp.1"]
        XCTAssertTrue(moveUp.waitForExistence(timeout: 3))
        moveUp.click()
        let primary = panel.buttons["sortKeyDirection.0"]
        XCTAssertEqual(primary.label, "切换 大小 方向")
        XCTAssertEqual(primary.value as? String, "降序")
        XCTAssertEqual(panel.buttons["sortKeyDirection.1"].label, "切换 访问时间 方向")
        captureWindow(window, named: "T184 - 排序优先级面板调整")

        // Place null/empty-value group at top so it is visible immediately, then add extension grouping.
        let nullPicker = window.popUpButtons["groupNullPlacementPicker"]
        XCTAssertTrue(nullPicker.waitForExistence(timeout: 3), panel.debugDescription)
        nullPicker.click()
        app.menuItems["空值置顶"].click()
        let addGroup = window.menuButtons["addGroupKeyMenu"]
        XCTAssertTrue(addGroup.waitForExistence(timeout: 3))
        addGroup.click()
        app.menuItems["扩展名"].click()

        let popoverClose = app.popovers.buttons["closeSortGroupPanel"]
        if popoverClose.waitForExistence(timeout: 1) {
            popoverClose.click()
        } else {
            app.typeKey(.escape, modifierFlags: [])
        }
        if panel.exists {
            panelButton.click()
        }
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))

        // Verify null/empty-value group header and summary with duration exist.
        XCTAssertFalse(window.buttons["activeSortSummary"].exists)
        XCTAssertTrue(window.staticTexts["groupedTotalSummary"].exists)
        XCTAssertTrue(window.buttons["collapseAllGroups"].isEnabled)
        XCTAssertTrue(window.buttons["expandAllGroups"].isEnabled)
        XCTAssertTrue(window.buttons["clearGroupingButton"].isEnabled)
        let nullToggle = window.buttons["groupToggle.null"]
        let nullSummary = window.staticTexts["groupSummary.null"]
        let movSummary = window.staticTexts["groupSummary.text:mov"]
        XCTAssertTrue(movSummary.waitForExistence(timeout: 5))
        let movSummaryText = (movSummary.value as? String) ?? movSummary.label
        XCTAssertTrue(movSummaryText.contains("01:35"), "Expected duration rollup 01:35, got: \(movSummaryText)")
        XCTAssertTrue(nullToggle.waitForExistence(timeout: 5))
        XCTAssertTrue(nullSummary.exists)
        let jpg = window.buttons["groupToggle.text:jpg"]
        XCTAssertTrue(jpg.exists)
        XCTAssertLessThan(nullToggle.frame.midY, jpg.frame.midY)
        // Both photos are in the same group. Name order would put Photo 2 first.
        let photoTwo = window.outlineRows.staticTexts["Photo 2.jpg"]
        XCTAssertTrue(photoTwo.exists && photoTen.exists)
        XCTAssertLessThan(photoTen.frame.midY, photoTwo.frame.midY)
        let nullSummaryBefore = (nullSummary.value as? String) ?? nullSummary.label
        captureWindow(window, named: "T184 - 扩展名分组与空值组")

        // Collapse null group: README disappears, summary stays unchanged.
        nullToggle.click()
        XCTAssertTrue(readme.waitForNonExistence(timeout: 3))
        let nullSummaryAfter = (nullSummary.value as? String) ?? nullSummary.label
        XCTAssertEqual(nullSummaryBefore, nullSummaryAfter)

        // Group-level selection toggles even while collapsed.
        let nullSelect = window.buttons["groupSelect.null"]
        XCTAssertTrue(nullSelect.waitForExistence(timeout: 3))
        nullSelect.click()
        XCTAssertEqual(nullSelect.value as? String, "all")
        captureWindow(window, named: "T184 - 空值组折叠后保持汇总与选中")

        // Expand null group again -> README returns.
        nullToggle.click()
        XCTAssertTrue(readme.waitForExistence(timeout: 3))

        // Open Command Center and clear grouping via command.
        app.typeKey("p", modifierFlags: [.command, .shift])
        let query = app.textFields["commandQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        query.typeText("> 取消分组")
        query.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(nullToggle.waitForNonExistence(timeout: 3))
        XCTAssertFalse(window.staticTexts["groupedTotalSummary"].exists)
        XCTAssertTrue(readme.exists)
        let report = window.outlineRows.staticTexts["Report.pdf"]
        XCTAssertTrue(report.exists && notes.exists)
        XCTAssertLessThan(report.frame.midY, notes.frame.midY)
    }

    @MainActor
    func testCrossWindowSortStateRemainsIndependent() {
        let app = launchFolio(arguments: ["--test-sort-group-items"])
        let firstWindow = app.windows.firstMatch
        let notes = firstWindow.staticTexts["Notes.md"]
        let report = firstWindow.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(report.exists)

        // Reverse sort in first window.
        reverseNameSort(in: app)
        let reversed = NSPredicate { _, _ in
            firstWindow.staticTexts["Notes.md"].frame.midY > firstWindow.staticTexts["Report.pdf"].frame.midY
        }
        expectation(for: reversed, evaluatedWith: app)
        waitForExpectations(timeout: 5)

        // Enable multi-window mode and open a second window (Cmd+N); it starts with default ascending order.
        app.menuBars.menuBarItems["Folio"].click()
        app.menuBars.menuItems["允许多个主窗口"].click()
        app.typeKey("n", modifierFlags: .command)
        let windows = app.windows.containing(.button, identifier: "toggleSplitPane")
        let twoWindows = NSPredicate { _, _ in windows.count >= 2 }
        expectation(for: twoWindows, evaluatedWith: app)
        waitForExpectations(timeout: 5)

        let secondWindow = windows.element(boundBy: 0)
        let otherWindow = windows.element(boundBy: 1)
        XCTAssertTrue(secondWindow.staticTexts["Notes.md"].waitForExistence(timeout: 5))
        let newWindowIsAscending = secondWindow.staticTexts["Notes.md"].frame.midY < secondWindow.staticTexts["Report.pdf"].frame.midY
        let originalWindowIsAscending = otherWindow.staticTexts["Notes.md"].frame.midY < otherWindow.staticTexts["Report.pdf"].frame.midY
        XCTAssertNotEqual(newWindowIsAscending, originalWindowIsAscending)
        captureWindow(secondWindow, named: "T184 - 双窗口各自保留排序方向（主）")
        captureWindow(otherWindow, named: "T184 - 双窗口各自保留排序方向（副）")
    }
}
