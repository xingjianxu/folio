import XCTest

@MainActor
final class WindowTimingUITests: XCTestCase {
    func testWindowFirstDrawAndRecentFiles() throws {
        continueAfterFailure = false
        for run in 1...3 {
            let fixture = try LiveBrowserFixture()
            defer { fixture.cleanUp() }
            try fixture.start()
            let entries = try (0..<5).map { index -> [String: Any] in
                let file = fixture.directory.appending(path: "Recent\(index).txt")
                try Data().write(to: file)
                return ["url": file.absoluteString, "opened": Date.now.timeIntervalSinceReferenceDate - Double(index)]
            }
            try JSONSerialization.data(withJSONObject: entries).write(to: fixture.data.appending(path: "recent-files.json"))
            let output = fixture.data.appending(path: "window-timing.json")
            let app = fixture.launch(arguments: ["-FolioTestWindowTiming"])
            defer { app.terminate() }
            try collect(output, run: run, kind: "launch")
            app.menuBars.menuBarItems["Folio"].click()
            app.menuBars.menuItems["允许多个主窗口"].click()
            app.typeKey("n", modifierFlags: .command)
            try collect(output, run: run, kind: "new")
            let windows = app.windows.containing(.button, identifier: "sidebar.recentFile.Recent0.txt")
            XCTAssertEqual(windows.count, 2)
        }
    }

    // Do not query accessibility while either draw is being timed.
    private func collect(_ output: URL, run: Int, kind: String) throws {
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: output.path) { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path), "No draw sample for \(kind) run \(run)")
        let timing = try JSONDecoder().decode([String: Double].self, from: Data(contentsOf: output))
        try FileManager.default.removeItem(at: output)
        let shell = try XCTUnwrap(timing["shell"])
        let recent = try XCTUnwrap(timing["recent"])
        let times = String(format: "shellMS=%.3f recentMS=%.3f", shell, recent)
        XCTContext.runActivity(named: "FolioWindow run=\(run) kind=\(kind) " + times) { _ in
            XCTAssertGreaterThan(shell, 0)
            XCTAssertGreaterThan(recent, 0)
        }
    }
}
