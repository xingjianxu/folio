#if os(macOS)
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Folio

@MainActor
struct LocalThumbnailTests {
    @Test func reusedListIconDropsPixelsOnReversalAndReplacement() async throws {
        try await withWindows { context, _, _, source, disk in
            let other = source.deletingLastPathComponent().appending(path: "other.png")
            try writeImage(to: other, width: 128, height: 128, green: true)
            let browser = BrowserState(client: LocalDirectorySource(context: context))
            await browser.loadPending()
            let red = try #require(browser.visibleItems.first { $0.name == source.lastPathComponent })
            let green = try #require(browser.visibleItems.first { $0.name == other.lastPathComponent })
            let schedule = ListIconSchedule()
            @MainActor func icon(_ item: BrowserItem) -> ListFileIcon {
                ListFileIcon(item: item, style: RowStyle(), points: 32, position: 3,
                             schedule: schedule, browser: browser)
            }
            let host = NSHostingView(rootView: icon(red))
            let frame = NSRect(x: 0, y: 0, width: 32, height: 32)
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }

            // Render the same cell throughout. Inspect the bitmap rather than
            // relying on file names, cache writes or a completed Task.
            enum Pixel { case red, green, fallback }
            @MainActor func pixel() throws -> Pixel {
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw POSIXError(.EINVAL) }
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let c = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
                    else { throw POSIXError(.EINVAL) }
                // Display profiles can mix some blue into the fixture's green.
                if c.redComponent > max(c.greenComponent, c.blueComponent) + 0.4 { return .red }
                if c.greenComponent > max(c.redComponent, c.blueComponent) + 0.4 { return .green }
                return .fallback
            }
            @MainActor func waitFor(_ expected: Pixel) async throws {
                let deadline = ContinuousClock.now + .seconds(3)
                while try pixel() != expected, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(15))
                }
                let actual = try pixel()
                try #require(actual == expected)
                #expect(host.fittingSize == frame.size)
            }

            schedule.update(40..<60, now: 1)
            try await waitFor(.fallback)
            #expect(try entries(disk).isEmpty)
            schedule.update(0..<20, now: 1.01)
            try await waitFor(.red)
            host.rootView = icon(green)
            #expect(try pixel() != .red)
            try await waitFor(.green)
            schedule.update(120..<140, now: 1.03)
            try await waitFor(.fallback)
            host.rootView = icon(red)
            schedule.update(0..<20, now: 1.05)
            try await waitFor(.red)

            try writeImage(to: source, width: 96, height: 96, green: true)
            browser.retryLoad()
            await browser.loadPending()
            host.rootView = icon(try #require(browser.visibleItems.first { $0.name == red.name }))
            try await waitFor(.green)
            try FileManager.default.moveItem(at: source, to: source.appendingPathExtension("old"))
            try writeImage(to: source, width: 96, height: 96)
            browser.retryLoad()
            await browser.loadPending()
            let replacement = try #require(browser.visibleItems.first { $0.name == red.name })
            try #require(replacement.id != red.id)
            host.rootView = icon(replacement)
            #expect(try pixel() != .green)
            try await waitFor(.red)
            var denied = replacement
            denied.resource?.capabilities.read = false
            host.rootView = icon(denied)
            try await waitFor(.fallback)
            _ = try await waitForEntries(4, in: disk)
        }
    }

    @Test func twoWindowsShareOneCacheEntryAndSelectPhysicalPixels() async throws {
        try await withWindows { first, second, id, source, disk in
            let cache = LocalThumbnails()
            async let left = cache.image(for: id, context: first, points: 32.25, displayScale: 2)
            async let right = cache.image(for: id, context: second, points: 100, displayScale: 1)
            let (a, b) = try await (left, right)
            #expect(a.width == 128 && a.height == 64)
            #expect(a === b)
            let cached = try #require(try await waitForEntries(1, in: disk).first)
            let sentinel = Date(timeIntervalSince1970: 1_700_000_000)
            try FileManager.default.setAttributes([.modificationDate: sentinel], ofItemAtPath: cached.path)
            let hit = try await cache.image(for: id, context: first, points: 100, displayScale: 1)
            #expect(hit === a)
            #expect(try FileManager.default.attributesOfItem(atPath: cached.path)[.modificationDate] as? Date == sentinel)

            let small = try await cache.image(for: id, context: second, points: 32, displayScale: 1, priority: .nearby)
            #expect(small.width == 32 && small.height == 16)
            _ = try await waitForEntries(2, in: disk)
            // In-place change retains the resource ID. Neither old resolution
            // should be reused when the browser observes a new revision.
            try writeImage(to: source, width: 80, height: 40)
            let changed = try await cache.image(for: id, context: first, points: 32.25, displayScale: 2)
            #expect(changed.width == 80 && changed.height == 40)
            _ = try await waitForEntries(3, in: disk)
            try FileManager.default.removeItem(at: source)
            await #expect(throws: DirectoryFailure.self) {
                try await cache.image(for: id, context: first, points: 32.25, displayScale: 2)
            }
        }
    }

    @Test func absentOrDamagedDiskEntryDoesNotPreventAnAuthorizedPreview() async throws {
        try await withWindows { context, _, id, source, disk in
            let firstCache = LocalThumbnails()
            let original = try await firstCache.image(for: id, context: context, points: 64, displayScale: 1)
            let file = try #require(try await waitForEntries(1, in: disk).first)
            try Data("invalid PNG".utf8).write(to: file)
            let hit = try await firstCache.image(for: id, context: context, points: 64, displayScale: 1)
            #expect(hit === original)
            let secondCache = LocalThumbnails()
            let regenerated = try await secondCache.image(for: id, context: context, points: 64, displayScale: 1)
            #expect(regenerated.width == 64 && regenerated.height == 32)
            let signature = Data([137, 80, 78, 71, 13, 10, 26, 10])
            let deadline = ContinuousClock.now + .seconds(3)
            while !(try Data(contentsOf: file).starts(with: signature)), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(15))
            }
            try #require(try Data(contentsOf: file).starts(with: signature))
            try FileManager.default.removeItem(at: file)
            let reused = try await secondCache.image(for: id, context: context, points: 64, displayScale: 1)
            #expect(reused === regenerated)

            let heic = source.deletingPathExtension().appendingPathExtension("heic")
            try writeImage(to: heic, width: 128, height: 64, type: .heic)
            let resource = try LocalFiles.resource(at: heic, source: context.source)
            let thumbnail = try await secondCache.image(for: resource.id, context: context, points: 64, displayScale: 1)
            #expect(thumbnail.width == 64 && thumbnail.height == 32)
            _ = try await waitForEntries(1, in: disk)
        }
    }

    @Test func rejectsPathsForeignIdentitiesAndCancelledRequests() async throws {
        try await withWindows { context, _, id, source, disk in
            var foreign = id
            foreign.source.instanceID = "foreign"
            var path = id
            path.objectID = source.path
            for invalid in [foreign, path] {
                do {
                    _ = try await LocalThumbnails.shared.image(for: invalid, context: context, points: 64, displayScale: 1)
                    Issue.record("Untrusted identity authorized")
                } catch let error as DirectoryFailure {
                    #expect(error.code == .accessDenied || error.code == .stale)
                }
            }
            let cancelled = Task {
                try await LocalThumbnails.shared.image(for: id, context: context, points: 64, displayScale: 2)
            }
            cancelled.cancel()
            await #expect(throws: CancellationError.self) { try await cancelled.value }
            #expect(try entries(disk).isEmpty)
        }
    }

    private func waitForEntries(_ count: Int, in directory: URL) async throws -> [URL] {
        let deadline = ContinuousClock.now + .seconds(3)
        var files = try entries(directory)
        while files.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
            files = try entries(directory)
        }
        try #require(files.count == count)
        return files
    }

    private func entries(_ directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" }
    }

    private func writeImage(to url: URL, width: Int, height: Int, green: Bool = false, type: UTType = .png) throws {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: green ? 0 : 0.8, green: green ? 0.8 : 0.2, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        try (bytes as Data).write(to: url)
    }

    private func withWindows(
        _ check: (FolioContext, FolioContext, FolioResourceID, URL, URL) async throws -> Void
    ) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "t\(UUID().uuidString.prefix(8))")
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let source = initial.appending(path: "image.png")
        try writeImage(to: source, width: 256, height: 128)
        let first = FolioContext(dataDirectory: data, initialDirectory: initial)
        let second = first
        try files.createDirectory(at: data.appending(path: "thumbnails-v1"), withIntermediateDirectories: true)
        let left = BrowserState(client: LocalDirectorySource(context: first))
        let right = BrowserState(client: LocalDirectorySource(context: second))
        await left.loadPending()
        await right.loadPending()
        let id = try #require(left.directory?.items.first?.resource?.id)
        try #require(right.directory?.items.first?.resource?.id == id)
        try await check(first, second, id, source, data.appending(path: "thumbnails-v1"))
        #expect(first.localReads.isEmpty && second.localReads.isEmpty)
    }
}
#endif
