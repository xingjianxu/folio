import XCTest

@MainActor
final class SidebarSettingsUITests: XCTestCase {
    func testPanelSwitchesApplyImmediatelyAndFollowTheActiveProfile() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data().write(to: fixture.directory.appending(path: "Keep.txt"))
        try fixture.start()
        let first = UUID()
        let json = """
        {"version":2,"activeProfile":"\(first)","profiles":[
          {"id":"\(first)","name":"原方案","values":{}},
          {"id":"\(UUID())","name":"工作","values":{}}
        ]}
        """
        try Data(json.utf8).write(to: fixture.data.appending(path: "settings.json"))
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let main = app.windows.containing(.button, identifier: "newLocationTab").firstMatch
        let file = main.outlineRows.staticTexts["Keep.txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        let panels = [
            ("layout.sidebarWorkspace", "sidebarWorkspace"),
            ("layout.sidebarFavorites", "sidebar.section.favorites"),
            ("layout.sidebarCollections", "sidebar.section.collections"),
            ("layout.sidebarLocations", "sidebar.section.locations"),
            ("layout.sidebarTree", "sidebar.section.tree"),
            ("layout.sidebarTagRules", "sidebar.tag.rules")
        ]
        let sidebar = main.descendants(matching: .any)
        let settings = app.settingsWindow
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.selectSettingsPage("外观")
        settings.radioButtons["侧边栏"].click()
        for (key, identifier) in panels {
            let panel = sidebar[identifier]
            XCTAssertTrue(panel.exists, identifier)
            let toggle = settings.checkBoxes[key]
            XCTAssertEqual(toggle.value as? Int, 1, key)
            toggle.click()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 4), identifier)
        }
        XCTAssertTrue(file.exists)
        XCTAssertFalse(main.buttons["sidebar.trash"].exists)

        settings.buttons["settings-profiles"].click()
        let picker = settings.popUpButtons["settings-profile"]
        picker.click()
        app.menuItems["工作"].click()
        for (_, identifier) in panels {
            XCTAssertTrue(sidebar[identifier].waitForExistence(timeout: 4), identifier)
        }
        picker.click()
        app.menuItems["原方案"].click()
        for (_, identifier) in panels {
            XCTAssertTrue(sidebar[identifier].waitForNonExistence(timeout: 4), identifier)
        }

        settings.selectSettingsPage("外观")
        settings.radioButtons["侧边栏"].click()
        settings.checkBoxes["layout.sidebarLocations"].click()
        XCTAssertTrue(main.buttons["sidebar.trash"].waitForExistence(timeout: 4))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
        app.terminate()
        app.launch()
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        for (key, identifier) in panels {
            XCTAssertEqual(sidebar[identifier].exists, key == "layout.sidebarLocations", identifier)
        }
        let narrow = app.windows.firstMatch
        resizeWindow(narrow, toWidth: 520)
        defer { resizeWindow(narrow, toWidth: 720) }
        narrow.buttons["floatingSidebar"].click()
        XCTAssertTrue(app.popovers.buttons["sidebar.trash"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.popovers.buttons["sidebar.section.tree"].exists)
        XCTAssertFalse(app.popovers.descendants(matching: .any)["sidebarWorkspace"].exists)
    }
}
