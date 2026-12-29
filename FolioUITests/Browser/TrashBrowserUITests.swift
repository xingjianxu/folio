import XCTest

@MainActor
final class TrashBrowserUITests: XCTestCase {
    func testBrowseTwoVolumesAndUnsupportedSource() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Ready.txt"))
        try fixture.start(withTrashFixture: true)
        for (volume, file) in [("Studio", "Draft.txt"), ("Archive", "Report.pdf")] {
            let bin = fixture.data.appending(path: volume)
            try Data("123".utf8).write(to: bin.appending(path: file))
        }
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let ready = window.outlineRows.staticTexts["Ready.txt"]
        XCTAssertTrue(ready.waitForExistence(timeout: 8))
        ready.click()
        window.buttons["sidebar.trash"].click()
        let draft = app.staticTexts["Draft.txt"]
        let report = app.staticTexts["Report.pdf"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(report.exists)
        captureWindow(window, named: "T104 两个设备的回收项")
        let picker = app.popUpButtons["trash.device"]
        func select(_ name: String) {
            picker.click()
            app.menuItems[name].click()
        }
        select("Studio")
        XCTAssertTrue(report.waitForNonExistence(timeout: 3))
        XCTAssertTrue(draft.exists)
        captureWindow(window, named: "T104 仅 Studio")
        select("Archive")
        XCTAssertTrue(report.waitForExistence(timeout: 3))
        XCTAssertFalse(draft.exists)
        captureWindow(window, named: "T104 仅 Archive")
        try FileManager.default.removeItem(at: fixture.data.appending(path: "Archive/Report.pdf"))
        app.buttons["trash.refresh"].click()
        XCTAssertTrue(app.staticTexts["废纸篓为空"].waitForExistence(timeout: 3))
        let archive = fixture.data.appending(path: "Archive")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: archive.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: archive.path) }
        app.buttons["trash.refresh"].click()
        XCTAssertTrue(app.staticTexts["Folio 无权读取此设备的废纸篓。"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["废纸篓为空"].exists)
        captureWindow(window, named: "T104 权限不足")
        select("ReadOnly")
        XCTAssertTrue(app.staticTexts["此设备不支持废纸篓，删除项目将永久移除。"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["废纸篓为空"].exists)
        captureWindow(window, named: "T104 不支持废纸篓")
        app.buttons["trash.close"].click()
        XCTAssertTrue(ready.waitForExistence(timeout: 3))
        XCTAssertEqual(try Data(contentsOf: fixture.data.appending(path: "Studio/Draft.txt")), Data("123".utf8))
    }
}
