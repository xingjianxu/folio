import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension FolioContext {
    func withLocalThumbnail<T: Sendable>(
        for id: FolioResourceID,
        pixels: UInt32,
        priority: ThumbnailPriority = .visible,
        _ operation: @MainActor (LocalRead, ThumbnailInfo) async throws -> T
    ) async throws -> T {
        guard id.source == source else { throw DirectoryFailure(.accessDenied) }
        func load() async throws -> T {
            let (read, receipt) = try await ThumbnailCache.shared.open(id, pixels: pixels, in: dataDirectory)
            defer { read.close() }
            try Task.checkCancellation()
            return try await operation(read, receipt)
        }
        do { return try await load() }
        catch POSIXError.ESTALE { return try await load() }
    }
}

/// Decode and publish only completed PNGs. The actor also serializes simultaneous
/// list and gallery requests for the same entry from different windows.
private actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private var writes = 0
    private var revisions: [String: String] = [:]
    private let edges = [32, 64, 128, 256, 512, 1024]

    func open(_ id: FolioResourceID, pixels: UInt32, in data: URL) throws -> (LocalRead, ThumbnailInfo) {
        try Task.checkCancellation()
        guard (1...1024).contains(pixels) else { throw POSIXError(.EINVAL) }
        let edge: Int = edges.first { $0 >= Int(pixels) } ?? 1024
        let file = try LocalFiles.url(for: id)
        let input = try LocalRead.open(url: file, id: id)
        defer { input.close() }
        func key(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let version = try key(LocalFiles.version(at: file))
        let directory = data.appending(path: "thumbnails-v1")
        let identity = key(id.objectID) + "-"
        let revision = identity + version + "-"
        let url = directory.appending(path: revision + String(edge) + ".png")
        let files = FileManager.default
        if !files.fileExists(atPath: url.path) {
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge
            ]
            let output = NSMutableData()
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let writer = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
            else { throw POSIXError(.EBADMSG) }
            CGImageDestinationAddImage(writer, thumb, nil)
            guard CGImageDestinationFinalize(writer),
                  try key(LocalFiles.version(at: file)) == version,
                  try LocalFiles.resource(at: file, source: id.source).id == id else { throw POSIXError(.ESTALE) }
            try Task.checkCancellation()
            try (output as Data).write(to: url, options: .atomic)
            writes += 1
            if writes % 128 == 0 { trim(directory: directory) }
        } else {
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        // Each revision has a bounded number of sizes. Avoid enumerating the
        // entire thumbnail directory every time a new row becomes visible.
        if revisions.count >= 8192 { revisions.removeAll(keepingCapacity: true) }
        if let old = revisions.updateValue(revision, forKey: identity), old != revision {
            for edge in edges {
                _ = unlink(directory.appending(path: old + String(edge) + ".png").path)
            }
        }
        let read = try LocalRead.open(url: url, id: nil)
        guard read.size <= 16 * 1024 * 1024 else { throw POSIXError(.EFBIG) }
        return (read, .init(sizeBytes: read.size, pixels: UInt32(edge), version: version))
    }

    private func trim(directory: URL) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let entries = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        var size = 0
        let sorted = entries.compactMap { url -> (URL, Date, Int)? in
            guard let values = try? url.resourceValues(forKeys: keys), let date = values.contentModificationDate,
                  let length = values.fileSize else { return nil }
            return (url, date, length)
        }.sorted { $0.1 > $1.1 }
        for (url, _, length) in sorted {
            size += length
            if size > 256 * 1024 * 1024 && url.pathExtension == "png" { _ = unlink(url.path) }
        }
    }
}
