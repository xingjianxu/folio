#if os(macOS)
import AVFoundation
import Testing
@testable import Folio

@MainActor
struct AudioAnalysisTests {
    @Test func authorizedToneMetadataAndScrub() async throws {
        let name = "AudioCalibration.m4a"
        let source = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../FolioUITests/Fixtures/" + name).standardizedFileURL
        let bytes = try Data(contentsOf: source)
        try await LocalBrowserFixture.withBrowser(files: [name]) { browser, root in
            let context = try #require(browser.localFiles?.context)
            let item = try #require(browser.visibleItems.first { $0.name == name })
            let resource = try #require(item.resource)
            let url = root.appending(path: name)
            try bytes.write(to: url)
            let playback = MediaPlayback()
            playback.player.isMuted = true
            let task = Task {
                try await context.withLocalRead(for: resource.id) { read in
                    try await playback.run(read: read, name: name)
                }
            }
            defer { task.cancel() }
            try await wait { playback.ready }
            let asset = try #require(playback.player.currentItem?.asset as? AVURLAsset)
            let trackID = try #require(playback.audioTrackID)
            let tags = await AudioTags.read(asset)
            #expect(tags.title == "Calibration")
            #expect(tags.artist == "Folio")
            #expect(tags.album == "Test Signals")
            let result = try await AudioAnalysis.read(asset, trackID: trackID, duration: playback.duration) { _ in }
            #expect(result.sampleRate == 16_000)
            #expect(result.channels == 1)
            #expect(result.dominantFrequency == 1_000)
            #expect(result.peaks[80] > 0.6)
            #expect(result.peaks[160] < 0.01)
            #expect(context.localReads.count == 1)
            await #expect(throws: CocoaError.self) {
                try await AudioAnalysis.read(asset, trackID: -1, duration: 8) { _ in }
            }
            playback.toggle()
            try await wait { playback.playing }
            playback.scrub(fraction: 0.8)
            try await wait { !playback.playing && abs(playback.player.currentTime().seconds - 6.4) < 0.01 }
            playback.scrub(fraction: .nan)
            #expect(abs(playback.elapsed - 6.4) < 0.01)
            playback.scrub(fraction: -1)
            try await wait { playback.player.currentTime().seconds == 0 }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(playback.audioTrackID == nil)
            #expect(context.localReads.isEmpty)
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test func longStereoStreamPublishesBoundedSnapshotsAndCancels() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeCalibrationFile(url)
        let asset = AVURLAsset(url: url)
        let tags = await AudioTags.read(asset)
        #expect(tags.title == nil && tags.artist == nil && tags.album == nil)
        var partials = 0
        let result = try await AudioAnalysis.read(asset, trackID: nil, duration: 600) { partial in
            if partials == 0 {
                #expect(partial.peaks[0] > 0.4)
                #expect(partial.peaks.last == 0)
            }
            #expect(partial.peaks.count == 640)
            #expect(partial.power.count == 1024)
            partials += 1
        }
        #expect((2...20).contains(partials))
        #expect(result.channels == 2)
        #expect(result.peaks[320] == 0)
        #expect(result.peaks[639] > 0.4)
        #expect(result.dominantFrequency == 500)
        let interrupted = Task {
            try await AudioAnalysis.read(asset, trackID: nil, duration: 600) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await interrupted.value }
    }

    // Stream ten minutes of opposite-phase channels, with a silent middle.
    private func writeCalibrationFile(_ url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let tone = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
        let silence = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
        tone.frameLength = 8_000
        silence.frameLength = 8_000
        let data = try #require(tone.floatChannelData)
        let quiet = try #require(silence.floatChannelData)
        for index in 0..<8_000 {
            data[0][index] = sin(Float(index) * .pi / 8) / 2
            data[1][index] = -data[0][index]
            quiet[0][index] = 0
            quiet[1][index] = 0
        }
        for second in 0..<600 {
            try file.write(from: (200..<400).contains(second) ? silence : tone)
        }
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }
}
#endif
