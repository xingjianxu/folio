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
    func testAddRemoteStorageFromBrowserShortcutAndMenu() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8), "浏览器窗口未出现")
        XCTAssertFalse(window.buttons["network-sidebar-add"].exists)
        let sheet = window.sheets.firstMatch
        let host = sheet.textFields["network-host"]
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(host.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.settingsWindow.exists)
        sheet.buttons["取消"].click()
        XCTAssertTrue(host.waitForNonExistence(timeout: 6), "取消后添加表单仍可见")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.data.appending(path: "network-connections.json").path))

        app.menuBars.menuBarItems["浏览"].click()
        app.menuItems["添加远程存储…"].firstMatch.click()
        XCTAssertTrue(host.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.settingsWindow.exists)
        sheet.radioButtons["SFTP"].click()
        host.click()
        host.typeText("bad host")
        sheet.buttons["network-save-connect"].click()
        XCTAssertTrue(sheet.staticTexts.containing(NSPredicate(format: "label CONTAINS 'SSH 别名' OR value CONTAINS 'SSH 别名'"))
            .firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        host.click()
        host.typeKey("a", modifierFlags: .command)
        host.typeText("work-sftp")
        XCTAssertEqual(host.value as? String, "work-sftp", "⌘A 应选中表单中的主机地址")
        sheet.buttons["network-save"].click()
        XCTAssertTrue(host.waitForNonExistence(timeout: 6), "仅保存后添加表单仍可见")
        XCTAssertFalse(app.settingsWindow.exists)
        let connection = window.buttons["network-sidebar-work-sftp"]
        XCTAssertTrue(connection.waitForExistence(timeout: 6), window.debugDescription)
        XCTAssertEqual(connection.value as? String, "未挂载")
        let mount = window.buttons["挂载"]
        XCTAssertTrue(mount.isHittable)
        XCTAssertGreaterThanOrEqual(mount.frame.minX, connection.frame.maxX)
        XCTAssertFalse(window.buttons["卸载"].exists)
        connection.rightClick()
        app.menuItems["隐藏“网络卷”"].click()
        XCTAssertTrue(connection.waitForNonExistence(timeout: 5), window.debugDescription)
        XCTAssertFalse(mount.exists)
        app.typeKey(",", modifierFlags: .command)
        let appearance = app.settingsWindow
        XCTAssertTrue(appearance.waitForExistence(timeout: 8))
        appearance.selectSettingsPage("外观")
        appearance.radioButtons["侧边栏"].click()
        appearance.buttons["layout.locationItems"].click()
        let networkToggle = app.checkBoxes["location.toggle.network"]
        XCTAssertTrue(networkToggle.waitForExistence(timeout: 5), appearance.debugDescription)
        networkToggle.click()
        XCTAssertTrue(connection.waitForExistence(timeout: 6), window.debugDescription)
        app.buttons["location.done"].click()
        XCTAssertTrue(app.buttons["location.done"].waitForNonExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(appearance.waitForNonExistence(timeout: 5))
        app.menuBars.menuBarItems["浏览"].click()
        app.menuItems["网络连接…"].firstMatch.click()
        let settings = app.settingsWindow
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "浏览菜单未打开网络连接设置")
        app.activate()
        XCTAssertTrue(settings.buttons["network-connect-work-sftp"].wait(for: \.isHittable, toEqual: true, timeout: 8),
                      "网络连接设置中没有已保存的 SFTP 连接")
        let data = try Data(contentsOf: fixture.data.appending(path: "network-connections.json"))
        let records = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(records.count, 1)
        XCTAssertNil(records.first?["receipt"])
        XCTAssertEqual((records.first?["connection"] as? [String: Any])?["kind"] as? String, "SFTP")
    }

    @MainActor
    func testAddRemoteStorageReportsConnectionFailureInBrowser() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        app.typeKey("k", modifierFlags: .command)
        let sheet = window.sheets.firstMatch
        let host = sheet.textFields["network-host"]
        XCTAssertTrue(host.waitForExistence(timeout: 8), app.debugDescription)
        sheet.radioButtons["SFTP"].click()
        host.click()
        host.typeText("sftp://127.0.0.1:1")
        sheet.buttons["network-save-connect"].click()
        let failure = window.staticTexts["远程存储连接"]
        XCTAssertTrue(failure.waitForExistence(timeout: 12), app.debugDescription)
        window.buttons["好"].click()
        let connection = window.buttons["network-sidebar-127.0.0.1"]
        XCTAssertTrue(connection.wait(for: \.isHittable, toEqual: true, timeout: 6), window.debugDescription)
        XCTAssertEqual(connection.value as? String, "未挂载")
        let mount = window.buttons["挂载"]
        XCTAssertTrue(mount.isHittable)
        mount.click()
        XCTAssertTrue(failure.waitForExistence(timeout: 12), app.debugDescription)
        window.buttons["好"].click()
        XCTAssertTrue(connection.wait(for: \.isHittable, toEqual: true, timeout: 6), window.debugDescription)
        connection.click()
        XCTAssertTrue(failure.waitForExistence(timeout: 12), app.debugDescription)
        window.buttons["好"].click()
        XCTAssertTrue(mount.wait(for: \.isHittable, toEqual: true, timeout: 6), window.debugDescription)
        XCTAssertFalse(app.settingsWindow.exists)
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
