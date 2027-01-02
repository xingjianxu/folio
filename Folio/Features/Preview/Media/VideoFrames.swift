#if os(macOS)
@preconcurrency import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Both the filmstrip and full-size capture share the player's authorized asset.
@MainActor
final class VideoFrames {
    private let strip: AVAssetImageGenerator
    private let snapshot: AVAssetImageGenerator
    private let track: AVAssetTrack
    private let mappings: [CMTimeMapping]
    private(set) var last: CMTime
    var canStep: Bool { !mappings.isEmpty }

    init(asset: AVAsset, track: AVAssetTrack, duration: CMTime) async {
        strip = AVAssetImageGenerator(asset: asset)
        strip.appliesPreferredTrackTransform = true
        let tolerance = CMTime(value: 1, timescale: 4)
        strip.requestedTimeToleranceBefore = tolerance
        strip.requestedTimeToleranceAfter = tolerance
        strip.maximumSize = CGSize(width: 176, height: 96)
        snapshot = AVAssetImageGenerator(asset: asset)
        snapshot.appliesPreferredTrackTransform = true
        snapshot.requestedTimeToleranceBefore = .zero
        snapshot.requestedTimeToleranceAfter = .zero
        self.track = track
        if (try? await track.load(.canProvideSampleCursors)) == true,
           let segments = try? await track.load(.segments) {
            mappings = segments.filter { !$0.isEmpty }.map(\.timeMapping)
        } else {
            mappings = []
        }
        let end = min(duration, mappings.last?.target.end ?? duration)
        last = max(.zero, end - CMTime(value: 1, timescale: 600_000))
        if let frame = await adjacent(to: last, step: 0) { last = frame }
    }

    func adjacent(to time: CMTime, forward: Bool) async -> CMTime? {
        await adjacent(to: time, step: forward ? 1 : -1)
    }

    private func adjacent(to time: CMTime, step: Int64) async -> CMTime? {
        await Self.sample(track: track, mappings: mappings, last: last, at: min(time, last), step: step)
    }

    // Cursors use media timestamps, not movie time. Even an untrimmed MP4
    // can start at a nonzero timestamp due to frame reordering.
    @concurrent
    private static func sample(track: AVAssetTrack, mappings: [CMTimeMapping], last: CMTime,
                               at time: CMTime, step: Int64) async -> CMTime? {
        guard let index = mappings.lastIndex(where: { $0.target.start <= time }) else {
            return mappings.first?.target.start
        }
        let map = mappings[index]
        let mediaTime = CMTimeMapTimeFromRangeToRange(time, fromRange: map.target, toRange: map.source)
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: mediaTime) else { return nil }
        cursor.stepInPresentationOrder(byCount: step)
        let pts = cursor.presentationTimeStamp
        if pts >= map.source.end, mappings.indices.contains(index + 1) {
            return mappings[index + 1].target.start
        }
        if pts < map.source.start, index > 0, step < 0 {
            return await sample(track: track, mappings: mappings, last: last,
                                at: map.target.start - CMTime(value: 1, timescale: 600_000), step: 0)
        }
        let target = CMTimeMapTimeFromRangeToRange(pts, fromRange: map.source, toRange: map.target)
        return max(map.target.start, min(last, target))
    }

    func thumbnails(count: Int, receive: (Int, CGImage) -> Void) async {
        guard count > 1 else { return }
        let times = (0..<count).map { index in
            CMTimeMultiplyByFloat64(last, multiplier: Double(index) / Double(count - 1))
        }
        let indices = Dictionary(grouping: times.indices, by: { times[$0] })
        for await frame in strip.images(for: Array(Set(times)).sorted()) {
            guard !Task.isCancelled else { return }
            if case let .success(time, image, _) = frame {
                for index in indices[time, default: []] { receive(index, image) }
            }
        }
    }

    func cancel() {
        strip.cancelAllCGImageGeneration()
        snapshot.cancelAllCGImageGeneration()
    }

    func capture(at time: CMTime) async throws -> VideoFrame {
        let frame = try await snapshot.image(at: max(.zero, min(time, last)))
        return try await VideoFrame.encode(frame.image, at: frame.actualTime)
    }
}

struct VideoFrame: Identifiable, Sendable {
    let id = UUID()
    let image: CGImage
    let time: CMTime
    let data: Data
    let suffix: String

    @concurrent
    static func encode(_ image: CGImage, at time: CMTime) async throws -> Self {
        // Preserve resolution. For large frames offer JPEG when the lossless
        // encoding would exceed the existing create-file request limit.
        for quality: Double? in [nil, 0.95, 0.8, 0.6] {
            try Task.checkCancellation()
            let data = NSMutableData()
            let type = quality == nil ? UTType.png : UTType.jpeg
            guard let output = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { break }
            let properties = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
            CGImageDestinationAddImage(output, image, properties)
            guard CGImageDestinationFinalize(output) else { continue }
            if data.length <= FileActionPlan.initialContentLimit {
                return Self(image: image, time: time, data: data as Data, suffix: quality == nil ? "png" : "jpg")
            }
        }
        throw ActionFailure.rejected("无法将当前帧编码为 4 MB 以内的图片。")
    }

    @MainActor
    func submit(name: String, beside reference: SavedResource, using localFiles: LocalDirectorySource) async throws -> FolioJobSnapshot {
        let source = localFiles.context.source
        let files = TransferSources(sources: [.reference(reference)])
        let resolved = try await files.resolve(in: source, page: localFiles.page(for:))
        guard let folder = resolved.selections.first?.origin, folder.capabilities.write else {
            throw ActionFailure.rejected("视频所在文件夹不可写。")
        }
        let action = FileAction.createFile(name: name + "." + suffix, in: folder.transferLocation, content: data)
        return try await localFiles.actions.submit(action)
    }
}
#endif
