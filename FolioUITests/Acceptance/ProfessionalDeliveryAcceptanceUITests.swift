import XCTest

@MainActor
final class ProfessionalDeliveryAcceptanceUITests: XCTestCase {
    func testDeferredShelfCopyPreservesDeliveredArchiveAcrossRelaunch() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let assets = fixture.directory.appending(path: "Assets")
        let output = fixture.directory.appending(path: "Output")
        for folder in [assets, output] {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let brief = fixture.directory.appending(path: "Brief.txt")
        let prior = output.appending(path: "Brief.txt")
        let notes = assets.appending(path: "Notes.txt")
        try Data("new brief".utf8).write(to: brief)
        try Data("approved brief".utf8).write(to: prior)
        try Data("release notes".utf8).write(to: notes)
        try fixture.start(withTrashFixture: true)
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 720)
        let rows = window.outlines["源面板文件列表"].outlineRows.staticTexts
        let shelf = window.buttons["shelfStatus"]
        let direction = window.descendants(matching: .any)["paneDirection"]
        let zipName = "Notes.txt.zip"

        // Put the conflict first so a pause-on-conflict implementation cannot pass.
        XCTAssertTrue(rows["Brief.txt"].waitForExistence(timeout: 8))
        rows["Brief.txt"].click()
        app.typeKey("s", modifierFlags: [.command, .shift])
        XCTAssertTrue(shelf.wait(for: \.label, toEqual: "暂存区，1 项", timeout: 5))
        rows["Assets"].doubleClick()
        XCTAssertTrue(rows["Notes.txt"].waitForExistence(timeout: 5))
        rows["Notes.txt"].click()
        direction.click()
        window.menuItems["压缩包"].hover()
        window.menuItems["快速压缩为 ZIP"].click()
        XCTAssertTrue(rows[zipName].waitForExistence(timeout: 7))
        let archive = try Data(contentsOf: assets.appending(path: zipName))
        rows[zipName].click()
        app.typeKey("s", modifierFlags: [.command, .shift])
        XCTAssertTrue(shelf.wait(for: \.label, toEqual: "暂存区，2 项", timeout: 5))
        window.buttons["goBack"].click()
        XCTAssertTrue(rows["Output"].waitForExistence(timeout: 5))
        rows["Output"].doubleClick()
        XCTAssertTrue(rows["Brief.txt"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(rows["Assets"].waitForExistence(timeout: 5))
        direction.click()
        window.menuItems["锁定目标"].click()
        shelf.click()
        let copy = app.buttons["shelfCopy"]
        XCTAssertTrue(copy.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        captureWindow(app.popovers.firstMatch, named: "T159 两个目录的暂存来源与目标")
        copy.click()
        let confirm = app.buttons["confirmTransfer"]
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, output.path)
        XCTAssertTrue(app.sheets.staticTexts["Brief.txt、Notes.txt.zip"].exists)
        captureWindow(window, named: "T159 同名项在前，默认延迟处理")
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))

        let jobs = window.buttons["jobStatus"]
        XCTAssertTrue(jobs.wait(for: \.label, toEqual: "等待决定 1", timeout: 7))
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        let waiting = app.staticTexts.matching(NSPredicate(
            format: "identifier BEGINSWITH 'jobState.' AND value == '等待决定'"
        )).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 6))
        let state = app.staticTexts[waiting.identifier]
        XCTAssertTrue(app.buttons["keepBoth.0"].exists)
        let delivered = output.appending(path: zipName)
        let identity = try files.attributesOfItem(atPath: delivered.path)[.systemFileNumber] as? NSNumber
        XCTAssertNotNil(identity)
        XCTAssertEqual(try Data(contentsOf: delivered), archive)
        XCTAssertEqual(try Data(contentsOf: prior), Data("approved brief".utf8))
        captureWindow(window.jobDock, named: "T159 ZIP 已交付，首项等待决定")

        app.terminate()
        app.launch()
        XCTAssertTrue(jobs.wait(for: \.label, toEqual: "等待决定 1", timeout: 8))
        jobs.click()
        window.showJobHistory()
        XCTAssertTrue(state.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["skipConflict.0"].waitForExistence(timeout: 5))
        captureWindow(window.jobDock, named: "T159 同一任务重启后只核对待决项")
        app.buttons["skipConflict.0"].click()
        expectation(for: NSPredicate(format: "value == '部分完成'"), evaluatedWith: state)
        waitForExpectations(timeout: 6)
        captureWindow(window.jobDock, named: "T159 核对后跳过旧冲突，保留已完成项")
        window.buttons["collapseJobs"].click()

        // The old conflict is no longer authorized. Resubmit only that source.
        XCTAssertTrue(rows["Brief.txt"].waitForExistence(timeout: 5))
        rows["Brief.txt"].click()
        app.typeKey("c", modifierFlags: [.control, .shift, .command])
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(app.staticTexts["transferDestination"].value as? String, output.path)
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(jobs.wait(for: \.label, toEqual: "等待决定 1", timeout: 7))
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        let keep = app.buttons["keepBoth.0"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.click()
        XCTAssertTrue(window.jobDock.staticTexts["Brief 2.txt"].waitForExistence(timeout: 7))
        captureWindow(window.jobDock, named: "T159 仅重新提交同名文件并保留双方")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: output.path).sorted(),
                       ["Brief 2.txt", "Brief.txt", zipName])
        XCTAssertEqual(try files.attributesOfItem(atPath: delivered.path)[.systemFileNumber] as? NSNumber, identity)
        XCTAssertEqual(try Data(contentsOf: delivered), archive)
        XCTAssertEqual(try Data(contentsOf: assets.appending(path: zipName)), archive)
        XCTAssertEqual(try Data(contentsOf: notes), Data("release notes".utf8))
        XCTAssertEqual(try Data(contentsOf: brief), Data("new brief".utf8))
        XCTAssertEqual(try Data(contentsOf: prior), Data("approved brief".utf8))
        XCTAssertEqual(try Data(contentsOf: output.appending(path: "Brief 2.txt")), Data("new brief".utf8))
    }
}
