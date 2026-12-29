#if os(macOS)
import AVFoundation
import Foundation
import Testing
@testable import Folio

@MainActor
struct MediaPlaybackTests {
    @Test func galleryAndRestoredPreviewPlaySeekAndReleaseOnSwitch() async throws {
        let names = ["A.wav", "B.wav"]
        try await LocalBrowserFixture.withBrowser(files: names) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let context = localFiles.context
            var previous: AVPlayer?
            for (index, name) in names.enumerated() {
                let item = try #require(browser.visibleItems.first { $0.name == name })
                let reference = try SavedResource(#require(item.resource))
                let duration = 6 + 25 * index
                let wave = silence(seconds: duration)
                let url = root.appending(path: name)
                try wave.write(to: url)
                let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
                guard case .media(let file) = try await request.load(item: index == 0 ? item : nil, localFiles: localFiles)
                else { Issue.record("Missing media route"); return }
                #expect(file == name)

                let playback = MediaPlayback()
                playback.player.isMuted = true
                let task = Task {
                    try await context.withLocalRead(for: reference.reference.id) { read in
                        try await playback.run(read: read, name: file)
                    }
                }
                defer { task.cancel() }
                try await wait { playback.ready }
                #expect(context.localReads.count == 1)
                #expect(previous?.currentItem == nil)
                #expect(!playback.hasVideo)
                #expect(playback.subtitles == nil)
                #expect(playback.duration == Double(duration))
                #expect(!playback.playing)
                playback.changeSpeed(1.5)
                playback.toggle()
                try await wait { playback.elapsed > 0.1 && playback.playing }
                #expect(playback.player.rate == 1.5)
                playback.changeSpeed(0.5)
                #expect(playback.player.rate == 0.5)
                playback.toggle()
                try await wait { !playback.playing }
                playback.seek(to: 2.5)
                try await wait { abs(playback.player.currentTime().seconds - 2.5) < 0.05 }
                playback.seek(to: Double(duration) - 0.3)
                playback.toggle()
                try await wait { playback.playing }
                try await wait { !playback.playing && playback.elapsed >= Double(duration) }
                playback.toggle()
                try await wait { playback.playing && playback.elapsed < 1 }
                previous = playback.player
                if index == 0 {
                    // SwiftUI can deliver onDisappear before it cancels .task.
                    playback.stop()
                    #expect(playback.player.rate == 0)
                    #expect(playback.player.currentItem == nil)
                }
                task.cancel()
                await #expect(throws: CancellationError.self) { try await task.value }
                #expect(playback.player.rate == 0)
                #expect(playback.player.currentItem == nil)
                #expect(context.localReads.isEmpty)
                #expect(try Data(contentsOf: url) == wave)
            }
        }
    }

    @Test func corruptMovieFailsAndReleasesRead() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Bad.mp4"]) { browser, root in
            let context = try #require(browser.localFiles?.context)
            let item = try #require(browser.visibleItems.first { $0.name == "Bad.mp4" })
            let resource = try #require(item.resource)
            try Data([1, 2, 3]).write(to: root.appending(path: item.name))
            let playback = MediaPlayback()
            await #expect(throws: (any Error).self) {
                try await context.withLocalRead(for: resource.id) { read in
                    try await playback.run(read: read, name: item.name)
                }
            }
            #expect(!playback.ready)
            #expect(playback.player.currentItem == nil)
            #expect(context.localReads.isEmpty)
        }
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }

    // A mono, signed 16-bit PCM test signal. Write in place so the original
    // resource identity from the browser fixture remains valid.
    private func silence(seconds: Int) -> Data {
        let count = UInt32(16_000 * seconds)
        var wave = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) }
        }
        append(count + 36)
        wave.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(8_000))
        append(UInt32(16_000))
        append(UInt16(2))
        append(UInt16(16))
        wave.append(Data("data".utf8))
        append(count)
        wave.append(Data(count: Int(count)))
        return wave
    }
}
#endif
