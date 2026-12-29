import XCTest

final class BreadcrumbUITests: XCTestCase {
    @MainActor
    func testSiblingAndAncestorChangePathAndContentsTogether() {
        let app = launchFolio(location: "cover")
        let window = app.windows.firstMatch
        XCTAssertTrue(window.buttons["breadcrumb.cover"].waitForExistence(timeout: 5))
        XCTAssertTrue(window.staticTexts["封面草稿.pdf"].exists)
        window.descendants(matching: .any)["pathSiblings"].click()
        app.menuItems["内页"].click()
        XCTAssertTrue(window.buttons["breadcrumb.pages"].waitForExistence(timeout: 3))
        XCTAssertTrue(window.staticTexts["内页草稿.pdf"].exists)
        XCTAssertEqual(window.buttons["sidebar.pages"].value as? String, "已选中")
        captureWindow(window, named: "T010 同级切换后")
        window.buttons["breadcrumb.projects"].click()
        XCTAssertTrue(window.staticTexts["Notes.md"].waitForExistence(timeout: 3))
        XCTAssertFalse(window.staticTexts["内页草稿.pdf"].exists)
        XCTAssertFalse(window.buttons["breadcrumb.album"].exists)
        XCTAssertFalse(window.buttons["breadcrumb.pages"].exists)
        XCTAssertEqual(window.buttons["sidebar.projects"].value as? String, "已选中")
        captureWindow(window, named: "T010 返回祖先后")
    }

    @MainActor
    func testRootAndCancelledEditPreserveLocation() {
        let app = launchFolio()
        let window = app.windows.firstMatch
        let root = window.buttons["breadcrumb.root"]
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        XCTAssertEqual(window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'breadcrumb.'")).count, 1)
        let arrows = window.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'pathSiblings'"))
        XCTAssertEqual(arrows.count, 0)
        window.buttons["editPath"].click()
        let field = window.textFields["pathEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "/示例文件")
        app.typeText("xyz")
        XCTAssertEqual(field.value as? String, "xyz")
        XCTAssertFalse(window.buttons["submitPath"].isEnabled)
        captureWindow(window, named: "T010 编辑无效路径")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(root.waitForExistence(timeout: 3))
        XCTAssertTrue(window.staticTexts["Report.pdf"].exists)
        captureWindow(window, named: "T010 取消编辑保留根位置")
    }
}
