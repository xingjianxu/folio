import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Keep the original bytes throughout editing. The display bitmap can be downsampled.
struct ImageEditSource: Sendable {
    let preview: PreviewImage
    private let original: Data
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    var fullFrame: ImageCrop { ImageCrop(width: preview.width, height: preview.height) }

    static func supports(_ source: CGImageSource, name: String, properties: [CFString: Any]) -> Bool {
        guard let type = CGImageSourceGetType(source) as String?,
              type == UTType.png.identifier || type == UTType.jpeg.identifier,
              UTType(filenameExtension: (name as NSString).pathExtension)?.identifier == type,
              CGImageSourceGetCount(source) == 1,
              properties[kCGImagePropertyDepth] as? Int == 8,
              let model = properties[kCGImagePropertyColorModel] as? String,
              model == kCGImagePropertyColorModelRGB as String || model == kCGImagePropertyColorModelGray as String,
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 48_000_000 / height else { return false }
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) == nil
    }

    @concurrent
    static func open(_ data: Data, name: String) async throws -> Self {
        let preview = try PreviewImage.decode(data, name: name)
        guard preview.supportsEditing else { throw ActionFailure.rejected("此图片仅支持只读预览。") }
        return Self(preview: preview, original: data)
    }

    @concurrent
    func encode(_ crop: ImageCrop) async throws -> Data {
        guard crop.changed else { return original }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(original as CFData, nil),
              let type = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let bitmap = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw ActionFailure.rejected("无法完整读取原始图片。")
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int32 ?? 1
        var image = CIImage(cgImage: bitmap).oriented(forExifOrientation: orientation)
        for _ in 0..<crop.turns { image = image.oriented(.right) }
        // Core Image measures y from the bottom, unlike the crop gesture.
        let region = CGRect(x: crop.rect.minX, y: crop.size.height - crop.rect.maxY,
                            width: crop.rect.width, height: crop.rect.height)
        let data = NSMutableData()
        let space = bitmap.colorSpace?.model == .rgb ? bitmap.colorSpace : CGColorSpace(name: CGColorSpace.sRGB)
        guard image.extent.size == crop.size, image.extent.contains(region),
              let output = Self.context.createCGImage(image, from: region, format: .RGBA8, colorSpace: space),
              let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else {
            throw ActionFailure.rejected("无法裁剪图片。")
        }
        var metadata = properties.filter { key, _ in
            [kCGImagePropertyTIFFDictionary, kCGImagePropertyExifDictionary,
             kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary].contains(key)
        }
        metadata[kCGImagePropertyOrientation] = 1
        if var tiff = metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = metadata[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = output.width
            exif[kCGImagePropertyExifPixelYDimension] = output.height
            metadata[kCGImagePropertyExifDictionary] = exif
        }
        if type as String == UTType.jpeg.identifier { metadata[kCGImageDestinationLossyCompressionQuality] = 0.95 }
        CGImageDestinationAddImage(destination, output, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ActionFailure.rejected("无法编码图片。") }
        return data as Data
    }
}
