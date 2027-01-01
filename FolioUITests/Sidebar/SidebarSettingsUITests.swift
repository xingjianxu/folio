import XCTest

@MainActor
final class SidebarSettingsUITests: XCTestCase {
    func testPanelSwitchesApplyImmediatelyAndFollowTheActiveProfile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let legacyPins = fixture.data.appending(path: "manual-order.json")
        try Data(#"{"version":1,"scopes":{"dir:legacy":{"entries":{"Keep.txt":{"isPinned":true}}}}}"#.utf8)
            .write(to: legacyPins)
        let first = UUID()
        let json = """
        {"version":2,"activeProfile":"\(first)","profiles":[
          {"id":"\(first)","name":"原方案","values":{"layout.sidebarWorkspace":false,"layout.sidebarPins":true}},
          {"id":"\(UUID())","name":"工作","values":{}}
        ]}
        """
        try Data(json.utf8).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let main = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let file = main.outlineRows.staticTexts["Keep.txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 8), "载入文件")
        let switcher = main.workspaceSwitcher
        XCTAssertTrue(switcher.wait(for: \.isHittable, toEqual: true, timeout: 4), main.toolbars.debugDescription)
        let panels = [
            ("layout.sidebarFavorites", "sidebar.section.favorites"),
            ("layout.sidebarRecentFiles", "sidebar.section.recentFiles"),
            ("layout.sidebarCollections", "sidebar.section.collections"),
            ("layout.sidebarLocations", "sidebar.section.locations"),
            ("layout.sidebarTree", "sidebar.section.tree")
        ]
        let sidebar = main.descendants(matching: .any)
        let settings = app.settingsWindow
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "打开设置")
        settings.selectSettingsPage("外观")
        settings.radioButtons["侧边栏"].click()
        XCTAssertFalse(settings.checkBoxes["layout.sidebarWorkspace"].exists)
        XCTAssertFalse(settings.checkBoxes["layout.sidebarPins"].exists)
        XCTAssertFalse(sidebar["sidebar.section.pins"].exists)
        let tagToggle = settings.checkBoxes["layout.sidebarTagRules"]
        let tagButton = main.buttons["statusTagRules"]
        XCTAssertFalse(tagToggle.exists)
        for (key, identifier) in panels {
            let panel = sidebar[identifier]
            XCTAssertTrue(panel.exists, identifier)
            let toggle = settings.checkBoxes[key]
            XCTAssertEqual(toggle.value as? Int, 1, key)
            toggle.click()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 4), identifier)
        }
        XCTAssertTrue(file.exists, "面板全部隐藏后文件仍可见")
        XCTAssertFalse(main.buttons["sidebar.trash"].exists)

        XCTAssertTrue(tagButton.exists)
        settings.selectSettingsPage("布局与工具栏")
        XCTAssertEqual(tagToggle.value as? Int, 1)
        tagToggle.click()
        XCTAssertTrue(tagButton.waitForNonExistence(timeout: 4))
        settings.buttons["settings-profiles"].click()
        let picker = settings.popUpButtons["settings-profile"]
        picker.click()
        app.menuItems["工作"].click()
        XCTAssertTrue(tagButton.waitForExistence(timeout: 4))
        for (_, identifier) in panels {
            XCTAssertTrue(sidebar[identifier].waitForExistence(timeout: 4), identifier)
        }
        picker.click()
        app.menuItems["原方案"].click()
        XCTAssertTrue(tagButton.waitForNonExistence(timeout: 4))
        for (_, identifier) in panels {
            XCTAssertTrue(sidebar[identifier].waitForNonExistence(timeout: 4), identifier)
        }

        settings.selectSettingsPage("外观")
        settings.radioButtons["侧边栏"].click()
        settings.checkBoxes["layout.sidebarLocations"].click()
        XCTAssertTrue(main.buttons["sidebar.trash"].waitForExistence(timeout: 4), "恢复位置列表")
        settings.selectSettingsPage("布局与工具栏")
        tagToggle.click()
        XCTAssertTrue(tagButton.waitForExistence(timeout: 4))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4), "关闭设置")
        XCTAssertTrue(switcher.wait(for: \.isHittable, toEqual: true, timeout: 4), main.toolbars.debugDescription)
        app.terminate()
        app.launch()
        XCTAssertTrue(file.waitForExistence(timeout: 8), "重启后载入文件")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyPins.path))
        XCTAssertFalse(sidebar["sidebar.section.pins"].exists)
        for (key, identifier) in panels {
            XCTAssertEqual(sidebar[identifier].exists, key == "layout.sidebarLocations", identifier)
        }
        let narrow = app.windows.firstMatch
        resizeWindow(narrow, toWidth: 520)
        defer { resizeWindow(narrow, toWidth: 720) }
        let floating = narrow.toolbars.buttons["floatingSidebar"]
        XCTAssertTrue(floating.wait(for: \.isHittable, toEqual: true, timeout: 4), narrow.toolbars.debugDescription)
        XCTAssertTrue(narrow.workspaceSwitcher.isHittable, narrow.toolbars.debugDescription)
        XCTAssertTrue(narrow.buttons["statusTagRules"].wait(for: \.isHittable, toEqual: true, timeout: 4))
        floating.click()
        XCTAssertTrue(app.popovers.buttons["sidebar.trash"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(app.popovers.buttons["sidebar.tag.rules"].exists)
        XCTAssertFalse(app.popovers.buttons["sidebar.section.tree"].exists)
        XCTAssertFalse(app.popovers.descendants(matching: .any)["sidebar.section.pins"].exists)
        XCTAssertFalse(app.popovers.descendants(matching: .any)["sidebarWorkspace"].exists)
    }
}
