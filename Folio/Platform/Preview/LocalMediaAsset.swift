#if os(macOS)
import AVFoundation
import UniformTypeIdentifiers

/// AVFoundation can request overlapping ranges, including a short probe
/// followed by an open-ended read. Keep all requests inside one read lease.
@MainActor
final class LocalMediaAsset: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    let asset: AVURLAsset
    private let read: LocalRead
    private let type: UTType?
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]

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
        asset.resourceLoader.setDelegate(self, queue: .main)
    }

    func cancel() {
        asset.cancelLoading()
        for request in requests.values { request.cancel() }
        requests.removeAll()
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == asset.url else { return false }
        let id = ObjectIdentifier(request)
        requests[id] = Task {
            defer { requests[id] = nil }
            do {
                try Task.checkCancellation()
                if let info = request.contentInformationRequest {
                    info.contentType = type?.identifier
                    info.contentLength = Int64(read.size)
                    info.isByteRangeAccessSupported = true
                }
                if let range = request.dataRequest { try await respond(to: range) }
                request.finishLoading()
            } catch {
                if !request.isCancelled { request.finishLoading(with: error) }
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        requests.removeValue(forKey: ObjectIdentifier(request))?.cancel()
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
