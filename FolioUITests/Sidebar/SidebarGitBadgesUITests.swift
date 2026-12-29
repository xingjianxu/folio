import XCTest

@MainActor
final class SidebarGitBadgesUITests: XCTestCase {
    func testGitChangesRefreshWithoutNavigationAndBrokenRepositoryStillOpens() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let project = fixture.directory.appending(path: "Project")
        let ordinary = fixture.directory.appending(path: "Other")
        // A minimal empty worktree doesn't require command-line Git on the VM.
        for path in [".git/refs/heads", ".git/objects", "Art"] {
            try files.createDirectory(at: project.appending(path: path), withIntermediateDirectories: true)
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: project.appending(path: ".git/HEAD"))
        try files.createDirectory(at: ordinary, withIntermediateDirectories: false)
        try Data("invalid".utf8).write(to: ordinary.appending(path: ".git"))
        try Data().write(to: ordinary.appending(path: "Notes.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let rows = window.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.tree.'"))
        let names = window.outlineRows.staticTexts
        XCTAssertTrue(names["Project"].waitForExistence(timeout: 8), window.debugDescription)
        let expand = window.buttons.matching(NSPredicate(format: "label == '展开Fixture'")).firstMatch
        expand.click()
        let clean = window.images["Git 工作区干净"]
        let dirty = window.images.matching(NSPredicate(format: "label == 'Git 有未提交的更改'"))
        XCTAssertTrue(clean.waitForExistence(timeout: 8), window.debugDescription)
        let projectRow = rows["Project"]
        XCTAssertEqual(clean.frame.midY, projectRow.frame.midY, accuracy: 8)
        XCTAssertLessThan(clean.frame.maxX, projectRow.frame.midX)
        XCTAssertEqual(rows["Fixture"].value as? String, "已选中")
        captureWindow(window, named: "空仓库与普通目录共用一棵树")
        let file = project.appending(path: "Art/Draft.txt")
        try Data("draft".utf8).write(to: file)
        XCTAssertTrue(dirty.firstMatch.waitForExistence(timeout: 9), window.debugDescription)
        XCTAssertEqual(dirty.firstMatch.frame.midY, rows["Project"].frame.midY, accuracy: 8)
        XCTAssertTrue(names["Other"].exists)
        XCTAssertEqual(rows["Fixture"].value as? String, "已选中")
        rows["Project"].click()
        XCTAssertTrue(names["Art"].waitForExistence(timeout: 5))
        XCTAssertEqual(rows["Project"].value as? String, "已选中")
        window.buttons.matching(NSPredicate(format: "label == '展开Project'")).firstMatch.click()
        XCTAssertTrue(dirty.element(boundBy: 1).waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertEqual(dirty.count, 2)
        captureWindow(window, named: "未提交更改标记项目和对应子目录，保留选区")
        try files.removeItem(at: file)
        XCTAssertTrue(clean.waitForExistence(timeout: 9), window.debugDescription)
        XCTAssertEqual(dirty.count, 0)
        rows["Other"].click()
        XCTAssertTrue(names["Notes.txt"].waitForExistence(timeout: 5))
        XCTAssertEqual(rows["Other"].value as? String, "已选中")
        captureWindow(window, named: "更改撤回后恢复干净标记，损坏仓库可正常打开")
    }
}
