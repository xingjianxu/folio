import Accelerate
import Foundation

/// Color values refer to the oriented preview, before display interpolation or compositing.
struct PreviewImageAnalysis {
    struct Sample: Equatable {
        let red, green, blue, alpha: UInt8

        var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    }

    private var pixels: vImage.PixelBuffer<vImage.Interleaved8x4>?
    let red, green, blue: [UInt]

    /// Retain the three small histograms for this preview, but only keep the full buffer while sampling.
    var canSample: Bool { pixels != nil }
    mutating func discardPixels() { pixels = nil }

    @concurrent
    static func analyze(_ image: CGImage) async throws -> sending Self {
        try Task.checkCancellation()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              var format = vImage_CGImageFormat(
                bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
              ) else { throw ImagePreviewFailure.undecodable }
        let pixels = try vImage.PixelBuffer<vImage.Interleaved8x4>(cgImage: image, cgImageFormat: &format)
        try Task.checkCancellation()
        pixels.unpremultiply(channelOrdering: .RGBA)
        var (red, green, blue, alpha) = pixels.histogram()
        // vImage maps fully transparent pixels to zero in all three channels.
        red[0] -= alpha[0]
        green[0] -= alpha[0]
        blue[0] -= alpha[0]
        return Self(pixels: pixels, red: red, green: green, blue: blue)
    }

    /// Both point and displayed bounds are in the scroll viewport's coordinates.
    func sample(at point: CGPoint, in frame: CGRect, turns: Int) -> Sample? {
        guard let pixels, (0..<4).contains(turns), frame.contains(point),
              frame.width.isFinite, frame.height.isFinite, !frame.isEmpty else { return nil }
        let swap = !turns.isMultiple(of: 2)
        let width = swap ? pixels.height : pixels.width
        let height = swap ? pixels.width : pixels.height
        let column = Int((point.x - frame.minX) / frame.width * CGFloat(width))
        let row = Int((point.y - frame.minY) / frame.height * CGFloat(height))
        guard (0..<width).contains(column), (0..<height).contains(row) else { return nil }

        // Undo clockwise quarter turns in integer pixels, including the first and last rows.
        let (x, y) = switch turns {
        case 1: (row, pixels.height - 1 - column)
        case 2: (pixels.width - 1 - column, pixels.height - 1 - row)
        case 3: (pixels.width - 1 - row, column)
        default: (column, row)
        }
        return pixels.withUnsafeBufferPointer { bytes in
            let index = y * pixels.bytesPerRow + x * 4
            guard bytes[index + 3] > 0 else { return nil }
            return Sample(red: bytes[index], green: bytes[index + 1], blue: bytes[index + 2], alpha: bytes[index + 3])
        }
    }
}
