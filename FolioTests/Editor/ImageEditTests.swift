#if os(macOS)
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Folio

@MainActor
struct ImageEditTests {
    private func image(type: UTType = .png, width: Int = 600, orientation: Int = 1) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Red upper left, blue lower left, transparent right.
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 150, width: width / 2, height: 150))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: 150))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Folio Test"]
        ]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func cropMovesClampsAndRotatesWithSelectedPixels() {
        var crop = ImageCrop(width: 600, height: 300)
        crop.select(from: CGPoint(x: 420, y: 240), to: CGPoint(x: 20.2, y: -70))
        #expect(crop.rect == CGRect(x: 20, y: 0, width: 400, height: 240))
        crop.move(by: CGSize(width: 300, height: 72))
        #expect(crop.rect == CGRect(x: 200, y: 60, width: 400, height: 240))
        let initial = crop
        crop.rotateRight()
        #expect(crop.rect == CGRect(x: 0, y: 200, width: 240, height: 400))
        for _ in 0..<3 { crop.rotateRight() }
        #expect(crop == initial)
        crop.select(from: CGPoint(x: 600, y: 300), to: CGPoint(x: 600, y: 300))
        #expect(crop.rect == CGRect(x: 599, y: 299, width: 1, height: 1))
    }

    @Test func fullResolutionCropKeepsTransparencyAndTopLeftOrigin() async throws {
        let data = try image(width: 6000)
        let edit = try await ImageEditSource.open(data, name: "Tiles.PNG")
        #expect(edit.preview.bitmap.width == 4096)
        var crop = edit.fullFrame
        #expect(try await edit.encode(crop) == data)
        crop.select(from: CGPoint(x: 2900, y: 10), to: CGPoint(x: 3200, y: 110))
        crop.rotateRight()
        let result = try await edit.encode(crop)
        let output = try PreviewImage.decode(result, name: "Tiles.PNG")
        #expect(output.dimensions == "100 × 300")
        #expect(output.supportsEditing)
        let samples = try await PreviewImageAnalysis.analyze(output.bitmap)
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 300)
        #expect(samples.sample(at: CGPoint(x: 50, y: 50), in: bounds, turns: 0)?.hex == "#FF0000")
        #expect(samples.sample(at: CGPoint(x: 50, y: 250), in: bounds, turns: 0) == nil)
    }

    @Test(arguments: 1...8)
    func exifIsAppliedOnceBeforeUserRotation(_ orientation: Int) async throws {
        let data = try image(type: .jpeg, orientation: orientation)
        let edit = try await ImageEditSource.open(data, name: "Tiles.jpg")
        var crop = edit.fullFrame
        crop.rotateRight()
        let result = try await edit.encode(crop)
        let output = try PreviewImage.decode(result, name: "Tiles.jpg")
        #expect(output.dimensions == crop.dimensions)
        #expect(output.camera.contains { $0.value == "Folio Test" })
        #expect(output.supportsEditing)
        let before = try await PreviewImageAnalysis.analyze(edit.preview.bitmap)
        let after = try await PreviewImageAnalysis.analyze(output.bitmap)
        let frame = CGRect(origin: .zero, size: crop.size)
        for x in [0.25, 0.75] {
            for y in [0.25, 0.75] {
                let point = CGPoint(x: frame.width * x, y: frame.height * y)
                let a = try #require(before.sample(at: point, in: frame, turns: 1))
                let b = try #require(after.sample(at: point, in: frame, turns: 0))
                #expect(abs(Int(a.red) - Int(b.red)) < 8)
                #expect(abs(Int(a.blue) - Int(b.blue)) < 8)
            }
        }
    }

    @Test func rejectsUnsupportedAndDisguisedFormats() async throws {
        let gif = try image(type: .gif)
        let png = try image()
        for (data, name) in [(gif, "a.gif"), (gif, "a.png"), (png, "a.dng"), (png, "a.jpg")] {
            #expect(try !PreviewImage.decode(data, name: name).supportsEditing)
            await #expect(throws: ActionFailure.self) { try await ImageEditSource.open(data, name: name) }
        }
    }

    @Test func animatedPNGIsViewOnly() async throws {
        let png = try image()
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let animated = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(animated, UTType.png.identifier as CFString, 2, nil))
        for _ in 0..<2 {
            CGImageDestinationAddImageFromSource(target, source, 0, nil)
        }
        try #require(CGImageDestinationFinalize(target))
        let data = animated as Data
        let frames = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetCount(frames) == 2)
        #expect(try !PreviewImage.decode(data, name: "Motion.png").supportsEditing)
        await #expect(throws: ActionFailure.self) { try await ImageEditSource.open(data, name: "Motion.png") }
    }

    @Test func browserSaveReplacesOnlyCurrentOriginalAndPreservesConflictDraft() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Tiles.png"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let item = try #require(browser.visibleItems.first { $0.name == "Tiles.png" })
            let url = root.appending(path: item.name)
            try image().write(to: url)
            browser.select([item.id])
            let session = try await FileEditSession.begin(item, using: localFiles)
            let edit = try await ImageEditSource.open(session.draft, name: item.name)
            var crop = edit.fullFrame
            crop.select(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 110, y: 100))
            session.draft = try await edit.encode(crop)
            let saved = try await session.save(in: browser)
            await browser.loadPending()
            #expect(browser.selectedIDs == [saved.id])
            #expect(try PreviewImage.decode(Data(contentsOf: url), name: saved.name).dimensions == "100 × 80")
            let reopened = try await ImageEditSource.open(session.draft, name: saved.name)
            var next = reopened.fullFrame
            next.rotateRight()
            session.draft = try await reopened.encode(next)
            let external = try image(width: 320)
            try external.write(to: url)
            await #expect(throws: ActionFailure.self) { try await session.save(in: browser) }
            #expect(session.hasChanges)
            #expect(try PreviewImage.decode(session.draft, name: saved.name).dimensions == "80 × 100")
            #expect(try Data(contentsOf: url) == external)
        }
    }
}
#endif
