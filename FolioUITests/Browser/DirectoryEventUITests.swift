import XCTest

final class DirectoryEventUITests: XCTestCase {
    @MainActor
    func testIndependentPanesTrackExternalChanges() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let child = fixture.directory.appending(path: "Art")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try Data().write(to: child.appending(path: "B.txt"))
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let labels = window.outlineRows.staticTexts
        let art = labels["Art"]
        XCTAssertTrue(art.waitForExistence(timeout: 7), window.debugDescription)
        art.doubleClick()
        let b = labels["B.txt"]
        XCTAssertTrue(b.waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(art.waitForExistence(timeout: 5))
        XCTAssertLessThan(b.frame.midX, art.frame.midX)

        let first = child.appending(path: "A.txt")
        let last = child.appending(path: "Z.txt")
        let other = fixture.directory.appending(path: "R.txt")
        try Data().write(to: first)
        try Data().write(to: other)
        let a = labels["A.txt"]
        let r = labels["R.txt"]
        XCTAssertTrue(a.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertTrue(r.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertLessThan(a.frame.midX, r.frame.midX)
        XCTAssertLessThan(a.frame.midY, b.frame.midY)
        XCTAssertEqual(window.outlineRows.count, 4)
        a.click()
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8)).hover()
        captureWindow(window, named: "T052 左右目录各新增一项")

        try FileManager.default.moveItem(at: first, to: last)
        let z = labels["Z.txt"]
        XCTAssertTrue(z.waitForExistence(timeout: 7), window.debugDescription)
        XCTAssertFalse(a.exists)
        XCTAssertGreaterThan(z.frame.midY, b.frame.midY)
        let selected = window.outlineRows.containing(.staticText, identifier: "Z.txt").firstMatch
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(r.exists)
        captureWindow(window, named: "T052 改名后重排并保持选择")

        try FileManager.default.removeItem(at: other)
        XCTAssertTrue(r.waitForNonExistence(timeout: 7))
        XCTAssertTrue(selected.isSelected)
        try FileManager.default.removeItem(at: last)
        XCTAssertTrue(z.waitForNonExistence(timeout: 7))
        XCTAssertEqual(window.outlineRows.count, 2)
        XCTAssertLessThan(b.frame.midX, art.frame.midX)
        captureWindow(window, named: "T052 分别移除后仅保留原文件及目录")
    }
}
