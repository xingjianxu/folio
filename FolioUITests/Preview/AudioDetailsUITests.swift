import XCTest

@MainActor
final class AudioDetailsUITests: XCTestCase {
    func testTaggedToneAndWaveformSeek() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        // Calibration is an offline 1 kHz test sine, four two-second raised
        // cosine envelopes, encoded as 16 kHz mono AAC with afconvert.
        for name in ["AudioCalibration.m4a", "MediaSilence.m4a"] {
            let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil))
            try FileManager.default.copyItem(at: source, to: fixture.directory.appending(path: name))
        }
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 900)
        let row = window.outlineRows.staticTexts["AudioCalibration.m4a"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()
        let wave = window.descendants(matching: .any)["audioWaveform"].firstMatch
        let title = window.staticTexts["audioTitle"]
        let credits = window.staticTexts["audioCredits"]
        let peak = window.staticTexts["audioPeak"]
        let time = window.staticTexts["mediaTime"]
        XCTAssertTrue(wave.waitForExistence(timeout: 10), window.debugDescription)
        XCTAssertTrue(peak.waitForExistence(timeout: 5), window.debugDescription)
        XCTAssertEqual(peak.value as? String, "峰值 1000 Hz")
        XCTAssertTrue(credits.waitForExistence(timeout: 5))
        XCTAssertEqual(credits.value as? String, "Folio · Test Signals")
        XCTAssertEqual(title.value as? String, "Calibration")
        XCTAssertEqual(time.value as? String, "0:00 / 0:08")
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        captureWindow(window, named: "T227 音频标签和测试信号频谱")
        let start = wave.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
        let end = wave.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: end)
        XCTAssertEqual(time.value as? String, "0:06 / 0:08")
        XCTAssertTrue(window.buttons["mediaPlay"].exists)
        captureWindow(window, named: "T227 波形拖动后暂停定位")
        window.buttons["gridItem.MediaSilence.m4a"].click()
        expectation(for: NSPredicate(format: "value == %@", "0:00 / 0:12"), evaluatedWith: time)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "MediaSilence.m4a")
        XCTAssertFalse(credits.exists)
        XCTAssertFalse(peak.exists)
        captureWindow(window, named: "T227 切换为无标签静音文件")
    }
}
