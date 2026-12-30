import AppKit
import XCTest

final class BrowserStatusBarUITests: XCTestCase {
    @MainActor
    func testStatusBarFolderOutlineAndButtonSpacing() throws {
        continueAfterFailure = false
        for (mode, showsTags) in [("light", true), ("dark", true), ("light", false)] {
            let fixture = try LiveBrowserFixture()
            defer { fixture.cleanUp() }
            try fixture.start()
            let settings = """
            {"version":1,"values":{"appearance.mode":"\(mode)","appearance.accent":"blue",
              "layout.sidebarTagRules":\(showsTags)}}
            """
            try Data(settings.utf8).write(to: fixture.data.appending(path: "settings.json"))
            let app = fixture.launch()
            defer { app.terminate() }
            let window = app.windows.firstMatch
            let folder = window.menuButtons["paneDirection"]
            XCTAssertTrue(folder.waitForExistence(timeout: 5))
            XCTAssertEqual(window.buttons["statusTagRules"].exists, showsTags)
            let ids = (showsTags ? ["statusTagRules"] : [])
                + ["toggleTerminal", "shelfStatus", "inboxButton", "jobStatus"]
            let buttons = [folder] + ids.map { window.buttons[$0] }
            let scenario = "\(mode) 规则打标\(showsTags ? "显示" : "隐藏")"
            captureWindow(window, named: "状态栏 \(scenario)")
            try checkStatusIcons(buttons, in: window, scenario: scenario)
        }
    }

    @MainActor
    private func checkStatusIcons(_ buttons: [XCUIElement], in window: XCUIElement, scenario: String) throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: window.screenshot().pngRepresentation))
        let frame = window.frame
        let scale = CGFloat(bitmap.pixelsWide) / frame.width
        let rects = buttons.map {
            $0.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
                .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        }
        let folder = try XCTUnwrap(rects.first)
        XCTAssertFalse(folder.isEmpty, scenario)
        let background = try XCTUnwrap(bitmap.colorAt(x: Int(folder.minX), y: Int(folder.midY))?.usingColorSpace(.sRGB))
        func contrast(_ color: NSColor) -> CGFloat {
            abs(color.brightnessComponent - background.brightnessComponent)
        }

        let row = try (Int(folder.minX)..<Int(folder.maxX)).map { x in
            try XCTUnwrap(bitmap.colorAt(x: x, y: Int(folder.midY))?.usingColorSpace(.sRGB))
        }
        let center = row.count / 2
        XCTAssertLessThan(contrast(row[center]), 0.05, scenario)
        for side in [row[..<center], row[center...]] {
            let edge = try XCTUnwrap(side.max { contrast($0) < contrast($1) })
            XCTAssertGreaterThan(contrast(edge), 0.2, scenario)
            XCTAssertLessThan(edge.saturationComponent, 0.1, scenario)
        }

        // Measure the visible edges, since the menu and buttons have different native insets.
        let spans = try rects.map { rect in
            let columns = (Int(rect.minX)..<Int(rect.maxX)).filter { x in
                (Int(rect.minY)..<Int(rect.maxY)).contains { y in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                    return contrast(color) > 0.1
                }
            }
            return try XCTUnwrap(columns.first)...XCTUnwrap(columns.last)
        }
        for (index, (left, right)) in zip(spans, spans.dropFirst()).enumerated() {
            let gap = CGFloat(right.lowerBound - left.upperBound - 1) / scale
            XCTAssertEqual(gap, 12, accuracy: 1.5, "\(scenario) 第 \(index + 1) 处间距")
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
