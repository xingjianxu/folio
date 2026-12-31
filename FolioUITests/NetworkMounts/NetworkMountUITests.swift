import XCTest

final class NetworkMountUITests: XCTestCase {
    @MainActor
    func testNetworkSettingsSaveReopenAndEditWithoutConnecting() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["浏览"].click()
        app.menuItems["网络连接…"].firstMatch.click()
        let window = app.settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        app.activate()
        XCTAssertTrue(window.buttons["network-add"].wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        window.buttons["network-add"].click()
        let host = app.textFields["network-host"]
        XCTAssertTrue(host.waitForExistence(timeout: 6), app.debugDescription)
        host.click()
        host.typeText("test.invalid")
        app.buttons["network-save"].click()
        XCTAssertTrue(window.buttons["network-connect-test.invalid"].waitForExistence(timeout: 6), window.debugDescription)
        captureWindow(window, named: "网络连接与组件状态")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 8))
        app.typeKey(",", modifierFlags: .command)
        let reopened = app.settingsWindow
        reopened.selectSettingsPage("网络连接")
        let edit = reopened.buttons["network-edit-test.invalid"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8), reopened.debugDescription)
        edit.click()
        XCTAssertTrue(host.waitForExistence(timeout: 4))
        XCTAssertEqual(host.value as? String, "test.invalid")
        let name = app.textFields["network-name"]
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Office")
        app.buttons["network-save"].click()
        XCTAssertTrue(reopened.buttons["network-connect-Office"].waitForExistence(timeout: 6), reopened.debugDescription)
    }

    @MainActor
    func testSidebarAddsSFTPAndRejectsInvalidHostBeforeConnecting() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let add = app.buttons["network-sidebar-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8), app.debugDescription)
        add.click()
        let host = app.textFields["network-host"]
        XCTAssertTrue(host.waitForExistence(timeout: 8), app.debugDescription)
        app.radioButtons["SFTP"].click()
        host.click()
        host.typeText("bad host")
        app.buttons["network-save-connect"].click()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'SSH 别名' OR value CONTAINS 'SSH 别名'"))
            .firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        host.click()
        host.typeKey("a", modifierFlags: .command)
        host.typeText("work-sftp")
        app.buttons["network-save"].click()
        XCTAssertTrue(app.buttons["network-sidebar-work-sftp"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["network-connect-work-sftp"].exists)
        let data = try Data(contentsOf: fixture.data.appending(path: "network-connections.json"))
        let records = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(records.count, 1)
        XCTAssertNil(records.first?["receipt"])
        XCTAssertEqual((records.first?["connection"] as? [String: Any])?["kind"] as? String, "SFTP")
    }

    @MainActor
    func testSSHHelperSeparatesTrustAndSecretPrompts() throws {
        continueAfterFailure = false
        let bundle = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "Folio.app")
        let executable = bundle.appending(path: "Contents/MacOS/Folio")
        for confirm in [true, false] {
            let process = Process()
            let output = Pipe()
            process.executableURL = executable
            process.arguments = [confirm ? "Trust test host (yes/no)?" : "Password for test host"]
            process.environment = ["SSH_ASKPASS": executable.path, "FOLIO_ASKPASS": "1",
                                   "SSH_ASKPASS_PROMPT": confirm ? "confirm" : ""]
            process.standardOutput = output
            try process.run()
            addTeardownBlock {
                if process.isRunning { process.terminate() }
            }
            let app = XCUIApplication(url: bundle)
            let deadline = Date() + 6
            while Date() < deadline && NSRunningApplication(processIdentifier: process.processIdentifier)?.isFinishedLaunching != true {
                Thread.sleep(forTimeInterval: 0.05)
            }
            let native = try XCTUnwrap(NSRunningApplication(processIdentifier: process.processIdentifier))
            XCTAssertTrue(native.isFinishedLaunching, "SSH helper not launched")
            native.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "SSH prompt inactive: \(app.state.rawValue), native=\(native.isActive), confirm=\(confirm)")
            let cancel = app.buttons["取消"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(app.secureTextFields.count, confirm ? 0 : 1)
            if confirm {
                cancel.click()
            } else {
                let field = app.secureTextFields.firstMatch
                field.click()
                field.typeText("fixture")
                app.buttons["继续"].firstMatch.click()
            }
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
            let exitDeadline = Date() + 5
            while process.isRunning && Date() < exitDeadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard !process.isRunning else { return XCTFail("SSH helper did not exit") }
            XCTAssertEqual(process.terminationStatus, confirm ? 1 : 0)
            let reply = output.fileHandleForReading.readDataToEndOfFile()
            XCTAssertEqual(reply, confirm ? Data() : Data("fixture\n".utf8))
        }
    }
}
