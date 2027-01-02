import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct LocalThumbnailRequest: Hashable, Sendable {
    let id: FolioResourceID
    let directory: URL
    let version: String
    let edge: Int

    @concurrent
    static func validate(_ id: FolioResourceID, directory: URL, pixels: UInt32) async throws -> Self {
        let read = try await LocalRead.open(id: id)
        defer { read.close() }
        let edge = [32, 64, 128, 256, 512, 1024].first(where: { $0 >= Int(pixels) }) ?? 1024
        return Self(id: id, directory: directory, version: read.version, edge: edge)
    }

    var diskURL: URL {
        func digest(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return directory.appending(path: "\(digest(id.objectID))-\(digest(version))-\(edge).png")
    }

    @concurrent
    func load() async throws -> (image: CGImage, disk: URL, generated: Bool) {
        let disk = diskURL
        let image: CGImage
        let generated: Bool
        if let cached = cachedImage(at: disk) {
            image = cached
            generated = false
        } else {
            let input = try await LocalRead.open(id: id)
            defer { input.close() }
            guard input.version == version else { throw POSIXError(.ESTALE) }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let source = input.imageSource(),
                  let decoded = CGImageSourceCreateThumbnailAtIndex(
                    source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary
                  ) else { throw POSIXError(.EBADMSG) }
            image = decoded
            generated = true
        }
        try Task.checkCancellation()
        let current = try await LocalRead.open(id: id)
        defer { current.close() }
        guard current.version == version else { throw POSIXError(.ESTALE) }
        return (image, disk, generated)
    }

    private func cachedImage(at url: URL) -> CGImage? {
        guard let read = try? LocalRead.open(url: url, id: nil) else { return nil }
        defer { read.close() }
        guard read.size <= 16 * 1024 * 1024, let source = read.imageSource(),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...edge).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...edge).contains(height)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(
            source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        )
    }
}

/// Disk writes never hold decode slots. Recency is collected on disk hits and
/// applied in batches during maintenance. Memory hits only use the bitmap cache.
actor ThumbnailDiskCache {
    private var writes: [URL: Int] = [:]
    private var accesses: [URL: Date] = [:]

    func accessed(_ url: URL) {
        accesses[url] = Date()
        if accesses.count >= 128 { flushAccesses() }
    }

    func store(_ image: CGImage, at url: URL) {
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer), data.length <= 16 * 1024 * 1024 else { return }
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try (data as Data).write(to: url, options: .atomic)
            writes[directory, default: 0] += 1
            if writes[directory] == 128 {
                writes[directory] = nil
                flushAccesses()
                trim(directory)
            }
        } catch {
            // The bitmap remains usable when the optional disk cache is unavailable.
        }
    }

    private func flushAccesses() {
        for (url, date) in accesses {
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        accesses.removeAll(keepingCapacity: true)
    }

    private func trim(_ directory: URL) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let entries = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        else { return }
        let sorted = entries.compactMap { url -> (URL, Date, Int)? in
            guard url.pathExtension == "png", let values = try? url.resourceValues(forKeys: keys),
                  let date = values.contentModificationDate, let size = values.fileSize else { return nil }
            return (url, date, size)
        }.sorted { $0.1 > $1.1 }
        var size = 0
        for (url, _, length) in sorted {
            size += length
            if size > 256 * 1024 * 1024 { try? files.removeItem(at: url) }
        }
    }
}
