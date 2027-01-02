import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImagePreviewFailure: String, Error {
    case undecodable = "图片已损坏或缺少可用的解码器"
    case tooLarge = "图片超过 256 MiB，无法在此预览"
}

struct PreviewImage: Sendable {
    let name: String
    let bitmap: CGImage
    let isRaw: Bool
    let supportsEditing: Bool
    var item: BrowserItem?
    private(set) var version: String?
    // The oriented original and its embedded or downsampled bitmap can differ.
    let width: Int
    let height: Int
    let camera: [(label: String, value: String)]

    var dimensions: String { "\(width) × \(height)" }

    #if os(macOS)
    @concurrent
    static func load(_ read: LocalRead, item: BrowserItem, edge: Int = 512) async throws -> Self {
        guard read.size <= 256 * 1024 * 1024 else { throw ImagePreviewFailure.tooLarge }
        guard let source = read.imageSource() else { throw ImagePreviewFailure.undecodable }
        var image = try decode(source, name: item.name, edge: edge)
        _ = try await read.read(offset: 0, count: 0, requireSameVersion: true)
        image.item = item
        image.version = read.version
        return image
    }
    #endif

    static func decode(_ data: Data, name: String) throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ImagePreviewFailure.undecodable }
        return try decode(source, name: name, edge: 4096)
    }

    private static func decode(_ source: CGImageSource, name: String, edge: Int) throws -> Self {
        guard let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              CGImageSourceGetCount(source) > 0 else { throw ImagePreviewFailure.undecodable }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]

        // RAW readers can return a camera preview or render one internally.
        // Force the original for regular images to bypass tiny EXIF thumbnails.
        func thumbnail(fromOriginal: Bool) -> CGImage? {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: fromOriginal,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
        }
        let isRaw = type.conforms(to: .rawImage)
        let preview = isRaw ? thumbnail(fromOriginal: false) : nil
        try Task.checkCancellation()
        guard let bitmap = preview ?? thumbnail(fromOriginal: true) else { throw ImagePreviewFailure.undecodable }
        let swap = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        let width = properties[swap ? kCGImagePropertyPixelHeight : kCGImagePropertyPixelWidth] as? Int
        let height = properties[swap ? kCGImagePropertyPixelWidth : kCGImagePropertyPixelHeight] as? Int
        return Self(name: name, bitmap: bitmap, isRaw: isRaw,
                    supportsEditing: ImageEditSource.supports(source, name: name, properties: properties),
                    width: width ?? bitmap.width, height: height ?? bitmap.height,
                    camera: cameraDetails(properties))
    }

    private static func cameraDetails(_ properties: [CFString: Any]) -> [(String, String)] {
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let dng = properties[kCGImagePropertyDNGDictionary] as? [CFString: Any]
        var rows: [(String, String)] = []
        func append(_ label: String, _ value: Any?) {
            if let string = value as? String, !string.isEmpty {
                rows.append((label, string))
            }
        }
        func number(_ key: CFString) -> Double? {
            guard let value = exif?[key] as? Double, value.isFinite, value > 0 else { return nil }
            return value
        }
        append("制造商", tiff?[kCGImagePropertyTIFFMake])
        append("相机", tiff?[kCGImagePropertyTIFFModel] ?? dng?[kCGImagePropertyDNGUniqueCameraModel])
        append("镜头", exif?[kCGImagePropertyExifLensModel])
        append("拍摄时间", exif?[kCGImagePropertyExifDateTimeOriginal])
        if let focal = number(kCGImagePropertyExifFocalLength) { append("焦距", "\(focal.formatted()) mm") }
        if let aperture = number(kCGImagePropertyExifFNumber) { append("光圈", "ƒ/\(aperture.formatted())") }
        if let exposure = number(kCGImagePropertyExifExposureTime) {
            let seconds = exposure < 1 ? "1/\((1 / exposure).formatted())" : exposure.formatted()
            append("曝光时间", "\(seconds) s")
        }
        if let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first {
            append("感光度", "ISO \(iso)")
        }
        return rows
    }
}
