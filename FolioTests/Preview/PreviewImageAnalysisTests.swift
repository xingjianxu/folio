import CoreGraphics
import Foundation
import Testing
@testable import Folio

struct PreviewImageAnalysisTests {
    private func swatches() throws -> CGImage {
        // Two rows of premultiplied sRGB. The width deliberately requires row padding in vImage.
        let bytes = Data([
            255, 0, 0, 255,   0, 255, 0, 255,    0, 0, 255, 255,
            0, 0, 0, 0,       128, 64, 0, 128,   32, 32, 32, 255
        ])
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        return try #require(CGImage(
            width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 12,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

    @Test(arguments: [0.25, 1.0, 2.0, 16.0])
    func zoomAndScrollMapBackToTheSamePixel(_ zoom: Double) async throws {
        let analysis = try await PreviewImageAnalysis.analyze(swatches())
        let frame = CGRect(x: 200 - 150 * zoom, y: 130 - 100 * zoom, width: 300 * zoom, height: 200 * zoom)
        let green = CGPoint(x: frame.midX, y: frame.midY - 50 * zoom)
        #expect(analysis.sample(at: green, in: frame, turns: 0)?.hex == "#00FF00")
        let orange = CGPoint(x: frame.midX, y: frame.midY + 50 * zoom)
        #expect(analysis.sample(at: orange, in: frame, turns: 0) == .init(red: 255, green: 128, blue: 0, alpha: 128))
    }

    @Test func rotationOfRectangularPreviewKeepsCorners() async throws {
        let analysis = try await PreviewImageAnalysis.analyze(swatches())
        let corners = [
            ["#FF0000", "#0000FF", "#202020", nil],
            [nil, "#FF0000", "#0000FF", "#202020"],
            ["#202020", nil, "#FF0000", "#0000FF"],
            ["#0000FF", "#202020", nil, "#FF0000"]
        ]
        for turns in 0...3 {
            let swap = !turns.isMultiple(of: 2)
            let frame = CGRect(x: -10, y: -15, width: swap ? 200 : 300, height: swap ? 300 : 200)
            let points = [
                CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX - 1, y: frame.minY),
                CGPoint(x: frame.maxX - 1, y: frame.maxY - 1), CGPoint(x: frame.minX, y: frame.maxY - 1)
            ]
            #expect(points.map { analysis.sample(at: $0, in: frame, turns: turns)?.hex } == corners[turns])
        }
    }

    @Test func transparentAndOutsideNeverReuseColor() async throws {
        let analysis = try await PreviewImageAnalysis.analyze(swatches())
        let frame = CGRect(x: 10, y: 10, width: 3, height: 2)
        for (x, y) in [(10, 11), (9, 10), (13, 10), (10, 9), (10, 12)] {
            #expect(analysis.sample(at: frame.origin, in: frame, turns: 0)?.hex == "#FF0000")
            #expect(analysis.sample(at: CGPoint(x: x, y: y), in: frame, turns: 0) == nil)
        }
        #expect(analysis.sample(at: .zero, in: .zero, turns: 0) == nil)
        #expect(analysis.sample(at: frame.origin, in: frame, turns: 5) == nil)
    }

    @Test func closingPickerKeepsOnlyTheHistogramUntilThePreviewChanges() async throws {
        var analysis = try await PreviewImageAnalysis.analyze(swatches())
        let bins = [analysis.red, analysis.green, analysis.blue]
        let bounds = CGRect(x: 0, y: 0, width: 3, height: 2)
        #expect(analysis.canSample)
        #expect(analysis.sample(at: .zero, in: bounds, turns: 0)?.hex == "#FF0000")
        analysis.discardPixels()
        #expect(!analysis.canSample)
        #expect(analysis.sample(at: .zero, in: bounds, turns: 0) == nil)
        #expect([analysis.red, analysis.green, analysis.blue] == bins)
    }

    @Test func transparentImageHasNoHistogramPeaks() async throws {
        let image = try swatches()
        let clear = try #require(image.cropping(to: CGRect(x: 0, y: 1, width: 1, height: 1)))
        let analysis = try await PreviewImageAnalysis.analyze(clear)
        #expect(analysis.red.max() == 0)
        #expect(analysis.green.max() == 0)
        #expect(analysis.blue.max() == 0)
    }

    @Test func histogramsIgnoreTransparencyAndUseUnpremultipliedValues() async throws {
        let analysis = try await PreviewImageAnalysis.analyze(swatches())
        for bins in [analysis.red, analysis.green, analysis.blue] {
            #expect(bins.count == 256)
            #expect(bins.reduce(0, +) == 5)
            #expect(bins[32] == 1)
        }
        #expect(analysis.red[255] == 2)
        #expect(analysis.red[0] == 2)
        #expect(analysis.green[128] == 1)
        #expect(analysis.green[255] == 1)
        #expect(analysis.blue[0] == 3)
        #expect(analysis.blue[255] == 1)
    }
}
