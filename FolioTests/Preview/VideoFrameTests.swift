#if os(macOS)
import AVFoundation
import ImageIO
import Testing
@testable import Folio

@MainActor
struct VideoFrameTests {
    @Test func exactFrameScrubAndQueuedExport() async throws {
        // The existing eight-second test signal has two frames per second
        // and a one-second offset between media and presentation timestamps.
        let name = "MediaSignal.mp4"
        let fixture = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../FolioUITests/Fixtures/" + name).standardizedFileURL
        let bytes = try Data(contentsOf: fixture)
        try await LocalBrowserFixture.withBrowser(files: [name]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == name })
            let reference = try SavedResource(#require(item.resource))
            let url = root.appending(path: name)
            try bytes.write(to: url)
            let playback = MediaPlayback()
            let task = Task {
                try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
                    try await playback.run(read: read, name: name)
                }
            }
            defer { task.cancel() }
            try await wait { playback.ready }
            let video = try #require(playback.video)
            try #require(video.canStep)
            #expect(video.last.seconds == 7.5)
            for index in 0..<16 {
                let time = CMTime(value: Int64(index), timescale: 2)
                #expect(await video.adjacent(to: time, forward: true)?.seconds == min(7.5, time.seconds + 0.5))
                #expect(await video.adjacent(to: time, forward: false)?.seconds == max(0, time.seconds - 0.5))
            }
            var thumbnails: [Int: Data] = [:]
            await video.thumbnails(count: 8) { index, image in
                thumbnails[index] = pixels(image)
                #expect(image.height <= 96)
            }
            #expect(thumbnails.count == 8)
            #expect(Set(thumbnails.values).count == 8)
            playback.step(forward: false)
            let first = try await playback.captureFrame()
            #expect(first.time.seconds == 0)
            playback.step(forward: true)
            playback.step(forward: true)
            playback.step(forward: false)
            try await wait { playback.player.currentTime().seconds == 0.5 }
            let next = try await playback.captureFrame()
            #expect(next.time.seconds == 0.5)
            #expect(next.data != first.data)
            playback.toggle()
            try await wait { playback.playing }
            playback.scrub(fraction: 0.8)
            try await wait { !playback.playing && playback.player.currentTime().seconds == 6.4 }
            let paused = try await playback.captureFrame()
            #expect(paused.time.seconds == 6)
            playback.step(forward: false)
            try await wait { playback.player.currentTime().seconds == 5.5 }
            playback.scrub(fraction: 1.1)
            playback.step(forward: true)
            playback.step(forward: true)
            try await wait { playback.player.currentTime().seconds == 7.5 }
            let last = try await playback.captureFrame()
            #expect(last.time.seconds == 7.5)
            #expect(playback.elapsed < playback.duration)
            #expect(last.suffix == "png")
            let output = root.appending(path: "Shot.png")
            #expect(!FileManager.default.fileExists(atPath: output.path))
            let accepted = try await last.submit(name: "Shot", beside: reference, using: localFiles)
            #expect(accepted.summary.kind == .createFile)
            let saved = try await localFiles.actions.watch(accepted.summary)
            #expect(saved.summary.state == .succeeded)
            let data = try Data(contentsOf: output)
            #expect(data == last.data)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            // Independently decode the fixed fixture at the player's real time.
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: fixture))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let expected = try await generator.image(at: playback.player.currentTime())
            #expect(pixels(image) == pixels(expected.image))
            #expect(pixels(image) != pixels(first.image))

            let collision = try await first.submit(name: "Shot", beside: reference, using: localFiles)
            let waiting = try await localFiles.actions.watch(collision.summary) { $0.summary.state != .waiting }
            try #require(waiting.summary.state == .waiting)
            let conflict = try #require(waiting.conflicts.first?.conflict)
            #expect(conflict.existing.displayName == "Shot.png")
            _ = try await localFiles.actions.resolve(conflict, in: waiting.summary, decision: .skip)
            #expect(try Data(contentsOf: output) == data)
            #expect(try Data(contentsOf: url) == bytes)
            try bytes.write(to: url, options: .atomic)
            await #expect(throws: (any Error).self) {
                try await first.submit(name: "Stale", beside: reference, using: localFiles)
            }
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Stale.png").path))
            task.cancel()
            _ = try? await task.value
            #expect(playback.video == nil)
            #expect(localFiles.context.localReads.isEmpty)
            await #expect(throws: (any Error).self) { try await playback.captureFrame() }
        }
    }

    @Test func largeFrameFitsCreateFileLimitWithoutReducingDimensions() async throws {
        // A full-HD noise signal does not compress into a 4 MB PNG.
        let width = 1920, height = 1080
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt32.self)
        var noise: UInt64 = 42
        for index in 0..<(width * height) {
            noise = noise &* 6364136223846793005 &+ 1
            pixels[index] = UInt32(noise >> 32)
        }
        let bitmap = try #require(context.makeImage())
        let frame = try await VideoFrame.encode(bitmap, at: .zero)
        #expect(frame.suffix == "jpg")
        #expect(frame.data.count <= FileActionPlan.initialContentLimit)
        let source = try #require(CGImageSourceCreateWithData(frame.data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == width)
        #expect(image.height == height)
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }

    private func pixels(_ image: CGImage) -> Data {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }
}
#endif
