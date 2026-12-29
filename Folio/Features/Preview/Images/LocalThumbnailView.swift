#if os(macOS)
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class LocalThumbnails {
    static let shared = LocalThumbnails()
    private let images = NSCache<NSString, CGImage>()
    private let slots = ThumbnailSlots()

    init() {
        images.totalCostLimit = 64 * 1024 * 1024
    }

    func image(
        for id: FolioResourceID, context: FolioContext, points: CGFloat, displayScale: CGFloat,
        priority: ThumbnailPriority = .visible
    ) async throws -> CGImage {
        let edge = (points * displayScale).rounded(.up)
        guard points > 0, displayScale > 0, edge.isFinite, edge >= 1 else { throw POSIXError(.EINVAL) }
        let pixels = UInt32(min(edge, 1024))
        return try await slots.run(priority: priority) {
            return try await load(id, context: context, pixels: pixels, priority: priority)
        }
    }

    private func load(_ id: FolioResourceID, context: FolioContext, pixels: UInt32,
                      priority: ThumbnailPriority) async throws -> CGImage {
        #if DEBUG
        let work = ScrollFrameProbe.active?.work
        if let work {
            work.thumbnails += 1
            work.inFlight += 1
            work.peakInFlight = max(work.peakInFlight, work.inFlight)
        }
        defer {
            work?.inFlight -= 1
            if Task.isCancelled { work?.cancellations += 1 }
        }
        #endif
        // Every lookup requires a fresh identity and permission check, even on a hit.
        return try await context.withLocalThumbnail(for: id, pixels: pixels, priority: priority) { read, reply in
            let resource = id.source.instanceID + ":" + id.objectID
            let key = "\(resource):\(reply.pixels):\(reply.version)" as NSString
            if let hit = images.object(forKey: key) {
                #if DEBUG
                work?.hits += 1
                #endif
                return hit
            }
            let image = try await Self.decode(read, limit: Int(reply.pixels))
            try Task.checkCancellation()
            if let hit = images.object(forKey: key) { return hit }
            images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
            return image
        }
    }

    @concurrent
    private static func decode(_ read: LocalRead, limit: Int) async throws -> CGImage {
        let data = try await read.read(offset: 0, count: Int(read.size))
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              (1...limit).contains(image.width), (1...limit).contains(image.height),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { throw POSIXError(.EBADMSG) }
        // A fresh bitmap has no retained compressed data provider or file.
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let bitmap = context.makeImage() else { throw POSIXError(.ENOMEM) }
        return bitmap
    }
}

extension BrowserItem {
    // Avoid submitting unsupported files in large, mixed directories.
    var supportsListThumbnail: Bool {
        guard kind == .file, resource?.capabilities.read == true else { return false }
        switch (name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "tif", "tiff", "webp", "bmp": return true
        default: return false
        }
    }
}

struct LocalThumbnailView: View {
    let item: BrowserItem
    let context: FolioContext?
    let points: CGFloat

    var body: some View {
        LocalThumbnailContent(item: item, context: context, points: points) { _ in
            Image(item: item)
                .resizable().scaledToFit()
                .foregroundStyle(.secondary)
        }
        .frame(width: points, height: points)
        .accessibilityHidden(true)
    }
}

struct LocalThumbnailContent<Placeholder: View>: View {
    let item: BrowserItem
    let context: FolioContext?
    let points: CGFloat
    @ViewBuilder let placeholder: (_ loading: Bool) -> Placeholder

    @Environment(\.displayScale) private var scale
    @State private var result: (Request, CGImage?)?

    private struct Request: Equatable {
        let resource: FolioResource?
        let modified: Date?
        let size: Int64?
        let points: CGFloat
        let scale: CGFloat
        let contextID: ObjectIdentifier?
    }

    var body: some View {
        let request = Request(
            resource: item.resource, modified: item.modifiedAt, size: item.byteCount, points: points, scale: scale,
            contextID: context.map(ObjectIdentifier.init)
        )
        let canLoad = request.contextID != nil && item.kind == .file && item.resource?.capabilities.read == true
        Group {
            if let result, result.0 == request, let image = result.1 {
                Image(image, scale: scale, label: Text(verbatim: item.name))
                    .resizable().scaledToFit()
                    .accessibilityIdentifier("previewImage." + item.name)
                    #if DEBUG
                    .onAppear { ScrollFrameProbe.active?.work.mounted.insert(item.name) }
                    .onDisappear { ScrollFrameProbe.active?.work.mounted.remove(item.name) }
                    #endif
            } else {
                placeholder(canLoad && result?.0 != request)
            }
        }
        .task(id: request) {
            result = nil
            guard canLoad, let context, ObjectIdentifier(context) == request.contextID,
                  let resource = item.resource else { return }
            let image = try? await LocalThumbnails.shared.image(
                for: resource.id, context: context, points: points, displayScale: scale
            )
            if !Task.isCancelled, ObjectIdentifier(context) == request.contextID { result = (request, image) }
        }
    }
}
#endif
