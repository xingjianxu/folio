#if os(macOS)
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class LocalThumbnails {
    static let shared = LocalThumbnails()
    private let images = NSCache<Key, CGImage>()
    private let validationSlots = ThumbnailSlots(capacity: 4)
    private let slots = ThumbnailSlots()
    private let disk = ThumbnailDiskCache()
    private var active: [LocalThumbnailRequest: Work] = [:]
    private var pendingWrites = 0

    private final class Key: NSObject {
        let request: LocalThumbnailRequest

        init(_ request: LocalThumbnailRequest) { self.request = request }

        override var hash: Int { request.hashValue }

        override func isEqual(_ object: Any?) -> Bool {
            (object as? Key)?.request == request
        }
    }

    private final class Work {
        var waiters: [UUID: CheckedContinuation<CGImage, any Error>] = [:]
        var task: Task<Void, Never>?
    }

    init() {
        images.totalCostLimit = 64 * 1024 * 1024
    }

    func image(
        for id: FolioResourceID, context: FolioContext, points: CGFloat, displayScale: CGFloat,
        priority: ThumbnailPriority = .visible
    ) async throws -> CGImage {
        guard id.source == context.source else { throw DirectoryFailure(.accessDenied) }
        let edge = (points * displayScale).rounded(.up)
        guard points > 0, displayScale > 0, edge.isFinite, edge >= 1 else { throw POSIXError(.EINVAL) }
        let pixels = UInt32(min(edge, 1024))
        let directory = context.dataDirectory.appending(path: "thumbnails-v1")
        do {
            return try await image(for: id, directory: directory, pixels: pixels, priority: priority)
        } catch POSIXError.ESTALE {
            return try await image(for: id, directory: directory, pixels: pixels, priority: priority)
        }
    }

    private func image(for id: FolioResourceID, directory: URL, pixels: UInt32,
                       priority: ThumbnailPriority) async throws -> CGImage {
        let request = try await validationSlots.run(priority: priority) {
            try await LocalThumbnailRequest.validate(id, directory: directory, pixels: pixels)
        }
        try Task.checkCancellation()
        let key = Key(request)
        if let image = images.object(forKey: key) {
            #if DEBUG
            ScrollFrameProbe.active?.work.thumbnails += 1
            ScrollFrameProbe.active?.work.hits += 1
            #endif
            return image
        }
        let waiter = UUID()
        let image = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CGImage, any Error>) in
                if let work = active[request] {
                    work.waiters[waiter] = continuation
                    slots.promote(request, to: priority)
                    return
                }
                let work = Work()
                active[request] = work
                work.waiters[waiter] = continuation
                work.task = Task {
                    let result: Result<CGImage, any Error>
                    do {
                        let loaded = try await slots.run(priority: priority, request: request) { try await load(request) }
                        try Task.checkCancellation()
                        images.setObject(loaded.image, forKey: key, cost: loaded.image.bytesPerRow * loaded.image.height)
                        if loaded.generated {
                            if pendingWrites < 16 {
                                pendingWrites += 1
                                Task {
                                    await disk.store(loaded.image, at: loaded.disk)
                                    pendingWrites -= 1
                                }
                            }
                        } else {
                            Task { await disk.accessed(loaded.disk) }
                        }
                        result = .success(loaded.image)
                    } catch {
                        result = .failure(error)
                    }
                    if active[request] === work { active[request] = nil }
                    for continuation in work.waiters.values { continuation.resume(with: result) }
                    work.waiters.removeAll()
                    work.task = nil
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard let work = self.active[request], let continuation = work.waiters.removeValue(forKey: waiter)
                else { return }
                if work.waiters.isEmpty {
                    self.active[request] = nil
                    work.task?.cancel()
                }
                continuation.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
        return image
    }

    private func load(_ request: LocalThumbnailRequest) async throws -> (image: CGImage, disk: URL, generated: Bool) {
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
        return try await request.load()
    }
}

extension BrowserItem {
    // Avoid submitting unsupported files in large, mixed directories.
    var supportsListThumbnail: Bool {
        guard kind == .file, resource?.capabilities.read == true else { return false }
        let suffix = (name as NSString).pathExtension.lowercased()
        return UTType(filenameExtension: suffix)?.conforms(to: .image) == true
            || ["heic", "heif", "avif", "jxl"].contains(suffix)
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
    var enabled = true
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

    private struct Load: Equatable {
        let request: Request
        let enabled: Bool
    }

    var body: some View {
        let request = Request(
            resource: item.resource, modified: item.modifiedAt, size: item.byteCount, points: points, scale: scale,
            contextID: context.map(ObjectIdentifier.init)
        )
        let canLoad = enabled && request.contextID != nil && item.kind == .file && item.resource?.capabilities.read == true
        Group {
            if canLoad, let result, result.0 == request, let image = result.1 {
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
        .task(id: Load(request: request, enabled: canLoad)) {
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
