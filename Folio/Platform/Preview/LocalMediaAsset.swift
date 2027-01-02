#if os(macOS)
import AVFoundation
import UniformTypeIdentifiers
import os

/// AVFoundation can request overlapping ranges, including a short probe
/// followed by an open-ended read. Keep all requests inside one read lease.
final class LocalMediaAsset: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    let asset: AVURLAsset
    private let read: LocalRead
    private let type: UTType?
    private struct Requests: Sendable {
        var loading: [ObjectIdentifier: Task<Void, Never>] = [:]
        var stopped = false
    }

    private let requests = OSAllocatedUnfairLock(initialState: Requests())
    private static let queue = DispatchQueue(label: "Folio media resource loading", qos: .userInitiated)

    init(read: LocalRead, name: String) {
        self.read = read
        let suffix = (name as NSString).pathExtension
        type = UTType(filenameExtension: suffix)
        let url = URL(string: "folio-media://local/\(UUID())")!.appendingPathExtension(suffix)
        asset = AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        super.init()
        asset.resourceLoader.setDelegate(self, queue: Self.queue)
    }

    func cancel() {
        let pending = requests.withLock { state in
            state.stopped = true
            let pending = state.loading
            state.loading.removeAll()
            return pending
        }
        asset.cancelLoading()
        for task in pending.values { task.cancel() }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == asset.url else { return false }
        let id = ObjectIdentifier(request)
        return requests.withLock { state in
            guard !state.stopped else { return false }
            state.loading[id] = Task {
                defer { requests.withLock { _ = $0.loading.removeValue(forKey: id) } }
                do {
                    try Task.checkCancellation()
                    if let info = request.contentInformationRequest {
                        info.contentType = type?.identifier
                        info.contentLength = Int64(read.size)
                        info.isByteRangeAccessSupported = true
                    }
                    if let range = request.dataRequest { try await respond(to: range) }
                    try Task.checkCancellation()
                    if !request.isCancelled { request.finishLoading() }
                } catch {
                    if !request.isCancelled { request.finishLoading(with: error) }
                }
            }
            return true
        }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        let task = requests.withLock { $0.loading.removeValue(forKey: ObjectIdentifier(request)) }
        task?.cancel()
    }

    private func respond(to range: AVAssetResourceLoadingDataRequest) async throws {
        guard let start = UInt64(exactly: range.requestedOffset),
              var offset = UInt64(exactly: range.currentOffset),
              let length = UInt64(exactly: range.requestedLength),
              offset >= start, offset <= read.size else { throw POSIXError(.EINVAL) }
        let end = range.requestsAllDataToEndOfResource ? read.size : min(read.size, start + length)
        while offset < end {
            let count = Int(min(256 * 1024, end - offset))
            let bytes = try await read.read(offset: offset, count: count)
            try Task.checkCancellation()
            range.respond(with: bytes)
            offset += UInt64(count)
        }
    }
}
#endif
