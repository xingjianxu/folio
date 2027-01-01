import XCTest

final class TagInterfaceUITests: XCTestCase {
    @MainActor
    func testSidebarTagTreeMixedInspectorAndHashNavigation() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let notes = window.outlineRows.staticTexts["Notes.md"]
        let photo2 = window.outlineRows.staticTexts["Photo 2.jpg"]
        let report = window.outlineRows.staticTexts["Report.pdf"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5), window.debugDescription)

        XCTAssertFalse(window.buttons["statusTagRules"].exists)

        // 1. Sidebar displays nested tag section (scroll below 目录树 in the compact 480pt window).
        let sidebarScroll = window.splitGroups.firstMatch.scrollViews.firstMatch
        let tagsHeader = window.buttons["sidebar.section.tags"]
        if !tagsHeader.isHittable {
            sidebarScroll.scroll(byDeltaX: 0, deltaY: -400)
        }
        XCTAssertTrue(tagsHeader.waitForExistence(timeout: 3), window.debugDescription)
        let designSidebarRow = window.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "sidebar.tag.", "标签 设计")
        ).firstMatch
        let deliverySidebarRow = window.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "sidebar.tag.", "标签 交付")
        ).firstMatch
        if !designSidebarRow.isHittable {
            sidebarScroll.scroll(byDeltaX: 0, deltaY: -400)
        }
        XCTAssertTrue(designSidebarRow.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(deliverySidebarRow.exists)

        // 2. Mixed selection in Inspector only mutates the explicitly toggled tag.
        notes.click()
        XCUIElement.perform(withKeyModifiers: .command) {
            photo2.click()
        }
        window.toolbars.buttons["toggleInspector"].click()

        let tagsSection = window.descendants(matching: .any)["inspectorTagsSection"]
        XCTAssertTrue(tagsSection.waitForExistence(timeout: 3), window.debugDescription)
        let designChip = tagsSection.buttons.matching(NSPredicate(format: "label == %@", "标签 设计")).firstMatch
        let pendingChip = tagsSection.buttons.matching(NSPredicate(format: "label == %@", "标签 待处理")).firstMatch
        let featuredChip = tagsSection.buttons.matching(NSPredicate(format: "label == %@", "标签 精选")).firstMatch
        XCTAssertTrue(designChip.waitForExistence(timeout: 3), tagsSection.debugDescription)
        XCTAssertEqual(designChip.value as? String, "已添加")
        XCTAssertEqual(pendingChip.value as? String, "部分已选")
        XCTAssertEqual(featuredChip.value as? String, "部分已选")
        captureWindow(window, named: "T166 检查器混合选区")

        // Clicking `待处理` promotes it to all selected items while leaving `设计` and `精选` untouched.
        pendingChip.click()
        let promoted = NSPredicate(format: "value == %@", "已添加")
        expectation(for: promoted, evaluatedWith: pendingChip)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(designChip.value as? String, "已添加")
        XCTAssertEqual(featuredChip.value as? String, "部分已选")

        // 3. Keyboard completion picker opens with recent & frequent tags.
        let addTagButton = window.buttons["inspectorAddTag"]
        XCTAssertTrue(addTagButton.exists)
        addTagButton.click()
        let pickerField = app.textFields["tagPickerField"]
        XCTAssertTrue(pickerField.waitForExistence(timeout: 3), app.debugDescription)
        pickerField.typeText("arch")
        let archiveOption = app.buttons.matching(NSPredicate(format: "label == %@", "归档")).firstMatch
        XCTAssertTrue(archiveOption.waitForExistence(timeout: 3), app.debugDescription)
        pickerField.typeKey(.return, modifierFlags: [])
        let archiveChip = tagsSection.buttons.matching(NSPredicate(format: "label == %@", "标签 归档")).firstMatch
        XCTAssertTrue(archiveChip.waitForExistence(timeout: 3), tagsSection.debugDescription)
        let doneButton = app.buttons["tagPickerDone"]
        XCTAssertTrue(doneButton.exists)
        doneButton.click()
        XCTAssertTrue(pickerField.waitForNonExistence(timeout: 3))
        captureWindow(window, named: "T166 键盘补全添加标签")

        notes.click()
        XCUIElement.perform(withKeyModifiers: .command) { report.click() }

        // 4. Clicking sidebar tag activates `#` navigation bar and filters visible list.
        if !designSidebarRow.isHittable {
            sidebarScroll.scroll(byDeltaX: 0, deltaY: -400)
        }
        designSidebarRow.click()
        let navBar = window.descendants(matching: .any)["tagNavigationBar"]
        XCTAssertTrue(navBar.waitForExistence(timeout: 3), window.debugDescription)
        XCTAssertTrue(notes.exists)
        XCTAssertTrue(photo2.exists)
        XCTAssertTrue(report.waitForNonExistence(timeout: 3))
        let summary = window.staticTexts["browserSummary"]
        expectation(for: NSPredicate(format: "value BEGINSWITH %@", "共 2 项 · 已选 1 项目"), evaluatedWith: summary)
        waitForExpectations(timeout: 3)
        notes.click()
        app.typeKey("a", modifierFlags: .command)
        expectation(for: NSPredicate(format: "value BEGINSWITH %@", "共 2 项 · 已选 2 项目"), evaluatedWith: summary)
        waitForExpectations(timeout: 3)
        captureWindow(window, named: "T166 侧栏标签筛选")

        window.buttons["clearTagFilter"].click()
        XCTAssertTrue(report.waitForExistence(timeout: 3))

        // 5. `#` navigation via Command Center (⇧⌘P).
        app.typeKey("p", modifierFlags: [.command, .shift])
        let commandQuery = app.textFields["commandQuery"]
        XCTAssertTrue(commandQuery.waitForExistence(timeout: 3))
        commandQuery.typeText("#delivery")
        let deliverySuggestion = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "交付")).firstMatch
        XCTAssertTrue(deliverySuggestion.waitForExistence(timeout: 3))
        commandQuery.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(navBar.waitForExistence(timeout: 3))
        XCTAssertTrue(report.waitForExistence(timeout: 3))
        XCTAssertTrue(notes.waitForNonExistence(timeout: 3))
        window.buttons["clearTagFilter"].click()
    }
}
