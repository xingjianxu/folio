#if os(macOS)
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Folio

@MainActor
struct PreviewImageTests {
    private func jpeg(orientation: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 640, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 320, y: 0, width: 320, height: 320))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Folio Camera"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifFNumber: 4, kCGImagePropertyExifFocalLength: 35,
                kCGImagePropertyExifISOSpeedRatings: [200], kCGImagePropertyExifExposureTime: 0.008
            ] as [CFString: Any],
            kCGImageDestinationEmbedThumbnail: true
        ]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test(arguments: 1...8)
    func jpegAppliesExifIncludingMirrorsAndKeepsOriginalResolution(_ orientation: Int) throws {
        let image = try PreviewImage.decode(jpeg(orientation: orientation), name: "Example.jpg")
        #expect(!image.isRaw)
        #expect(image.width == (orientation < 5 ? 640 : 320))
        #expect(image.height == (orientation < 5 ? 320 : 640))
        #expect(image.bitmap.width == image.width)
        #expect(image.bitmap.height == image.height)
        let context = try #require(CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.draw(image.bitmap, in: CGRect(x: 0, y: 0, width: 2, height: 2))
        let topLeft = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect((topLeft[0] > topLeft[2]) == [1, 4, 5, 6].contains(orientation))
        let values = image.camera.map(\.value)
        #expect(values.contains("Folio Camera"))
        #expect(values.contains("ISO 200"))
        #expect(values.contains("35 mm"))
        #expect(values.contains("ƒ/4"))
        #expect(values.contains("1/125 s"))
    }

    @Test func galleryAndPinnedImagesUseReadOnlyDescriptorsAndRejectReplacement() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["A.jpg"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "A.jpg" })
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            let file = root.appending(path: item.name)
            let data = try jpeg(orientation: 8)
            try data.write(to: file)
            let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            for input in [item, nil] {
                guard case .image(let image) = try await request.load(item: input, localFiles: localFiles) else {
                    Issue.record("Expected image")
                    return
                }
                #expect(image.dimensions == "320 × 640")
                #expect(localFiles.context.localReads.isEmpty)
            }
            #expect(try Data(contentsOf: file) == data)
            #expect(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == modified)
            try FileManager.default.moveItem(at: file, to: root.appending(path: "Old.jpg"))
            try jpeg(orientation: 1).write(to: file)
            // The live reader can follow a moved inode, while restoring a
            // fixed pane requires the saved path and identity to match.
            guard case .image(let moved) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Lost the original identity")
                return
            }
            #expect(moved.dimensions == "320 × 640")
            await #expect(throws: ActionFailure.self) { try await request.load(item: nil, localFiles: localFiles) }
            #expect(localFiles.context.localReads.isEmpty)
        }
    }

    @Test func malformedAndOversizedRawReportDifferentFailuresAndReleaseReads() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Broken.X3F"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "Broken.X3F" })
            let reference = try SavedResource(#require(item.resource))
            let request = PreviewRequest(reference: reference, revision: item.resource, localFiles: localFiles)
            guard case .unavailableImage(.undecodable) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Expected decoder failure")
                return
            }
            #expect(localFiles.context.localReads.isEmpty)
            let handle = try FileHandle(forWritingTo: root.appending(path: item.name))
            try handle.truncate(atOffset: 256 * 1024 * 1024 + 1)
            try handle.close()
            guard case .unavailableImage(.tooLarge) = try await request.load(item: item, localFiles: localFiles) else {
                Issue.record("Expected size limit")
                return
            }
            #expect(localFiles.context.localReads.isEmpty)
        }
    }
}
#endif
