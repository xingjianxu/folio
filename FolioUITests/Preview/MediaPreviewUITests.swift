import XCTest

@MainActor
final class MediaPreviewUITests: XCTestCase {
    func testGalleryTracksPlaybackAndSwitchToAudio() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        // Offline test signals made with FFmpeg's testsrc2 and anullsrc.
        // The video has two silent AAC tracks (eng, zho) and a mov_text cue
        // ("Test signal", fra). The longer audio file contains only silence.
        for name in ["MediaSignal.mp4", "MediaSilence.m4a"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil))
            try FileManager.default.copyItem(at: url, to: fixture.directory.appending(path: name))
        }
        try Data([1, 2]).write(to: fixture.directory.appending(path: "Broken.mp4"))
        try fixture.start()
        let app = fixture.launch(arguments: ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        resizeWindow(window, toWidth: 900)
        let movie = window.outlineRows.staticTexts["MediaSignal.mp4"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        movie.click()
        window.menuButtons["browserViewMenu"].click()
        app.menuItems["画廊"].click()

        let any = window.descendants(matching: .any)
        let time = window.staticTexts["mediaTime"]
        let play = window.buttons["mediaPlay"]
        let pause = window.buttons["mediaPause"]
        let subtitles = any["mediaSubtitles"].firstMatch
        let audio = any["mediaAudio"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), window.debugDescription)
        XCTAssertEqual(time.value as? String, "0:00 / 0:08")
        XCTAssertTrue(window.staticTexts["previewReadOnly"].exists)
        audio.click()
        captureWindow(window, named: "T225 双音轨视频")
        XCTAssertTrue(app.menuItems["中文"].exists)
        app.menuItems["英语"].click()
        subtitles.click()
        app.menuItems["法语"].click()
        any["mediaSpeed"].firstMatch.click()
        app.menuItems["1.5×"].click()
        play.click()
        XCTAssertTrue(pause.waitForExistence(timeout: 4), window.debugDescription)
        expectation(for: NSPredicate(format: "value != %@", "0:00 / 0:08"), evaluatedWith: time)
        waitForExpectations(timeout: 4)
        pause.click()
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        captureWindow(window, named: "T225 字幕和倍速暂停")
        audio.click()
        captureWindow(window, named: "T225 切换后的音轨选择")
        app.typeKey(.escape, modifierFlags: [])
        play.click()
        window.buttons["gridItem.MediaSilence.m4a"].click()
        expectation(for: NSPredicate(format: "value == %@", "0:00 / 0:12"), evaluatedWith: time)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(play.exists)
        XCTAssertFalse(subtitles.exists)
        audio.click()
        XCTAssertFalse(app.menuItems["中文"].exists)
        XCTAssertFalse(app.menuItems["英语"].exists)
        captureWindow(window, named: "T225 切换为无字幕音频")
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["gridItem.MediaSignal.mp4"].click()
        window.buttons["gridItem.Broken.mp4"].click()
        XCTAssertTrue(any["mediaUnavailable"].firstMatch.waitForExistence(timeout: 8), window.debugDescription)
        XCTAssertFalse(play.exists)
        XCTAssertFalse(pause.exists)
        XCTAssertFalse(subtitles.exists)
        captureWindow(window, named: "T225 不可播放时保留系统打开")
    }
}
