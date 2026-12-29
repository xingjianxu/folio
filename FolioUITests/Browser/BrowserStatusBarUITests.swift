import AppKit
import XCTest

final class BrowserStatusBarUITests: XCTestCase {
    @MainActor
    func testSourceFolderUsesNeutralColorInBothAppearances() throws {
        for mode in ["light", "dark"] {
            let fixture = try LiveBrowserFixture()
            defer { fixture.cleanUp() }
            try fixture.start()
            let settings = #"{"version":1,"values":{"appearance.mode":"\#(mode)","appearance.accent":"blue"}}"#
            try Data(settings.utf8).write(to: fixture.data.appending(path: "settings.json"))
            let app = fixture.launch()
            defer { app.terminate() }
            let window = app.windows.firstMatch
            let folder = window.menuButtons["paneDirection"]
            XCTAssertTrue(folder.waitForExistence(timeout: 5))
            captureWindow(window, named: "源面板文件夹 \(mode)")

            // The solid center must be neutral and distinct from the bar behind it.
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: folder.screenshot().pngRepresentation))
            let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)
            let color = try XCTUnwrap(center?.usingColorSpace(.sRGB))
            let background = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(abs(color.brightnessComponent - background.brightnessComponent), 0.2, mode)
            XCTAssertLessThan(color.saturationComponent, 0.1, "\(mode) 文件夹颜色 \(color)")
        }
    }

    @MainActor
    func testSummaryFollowsTheSourceAndKeepsCountsInNarrowLayouts() {
        let app = launchFolio(arguments: ["-FolioTestWindowSizes"])
        let window = app.windows.firstMatch
        let summary = window.staticTexts["browserSummary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 5), window.debugDescription)
        resizeWindow(window, toWidth: 720)
        XCTAssertEqual(window.frame.width, 720, accuracy: 2)
        window.buttons["sidebar.projects"].click()
        let album = window.outlineRows.staticTexts["画册"]
        album.click()
        XCTAssertEqual(summary.value as? String, "已选 1 项，共 2 项 · 大小未知")
        XCUIElement.perform(withKeyModifiers: .command) { window.outlineRows.staticTexts["Notes.md"].click() }
        XCTAssertTrue((summary.value as? String)?.contains("另有 1 项大小未知") == true)
        captureWindow(window, named: "T023 混合选区单列未知大小")

        window.toolbars.buttons["toggleSplitPane"].click()
        window.outlineRows.staticTexts["Report.pdf"].click()
        XCTAssertTrue((summary.value as? String)?.hasPrefix("已选 1 项，共 4 项") == true)
        captureWindow(window, named: "T023 活跃右栏已选一项")
        window.descendants(matching: .any)["paneDirection"].click()
        app.menuItems["交换源和目标"].click()
        window.toolbars.buttons["toggleSplitPane"].click()
        window.toolbars.buttons["toggleInspector"].click()
        XCTAssertTrue(window.staticTexts["windowInspectorTitle"].waitForExistence(timeout: 3))
        XCTAssertTrue((summary.value as? String)?.hasPrefix("已选 2 项，共 2 项") == true)
        captureWindow(window, named: "T023 恢复左栏选区后收窄文件区")
    }
}
