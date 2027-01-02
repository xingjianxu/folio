#if os(macOS)
import AVFoundation
import Observation

@MainActor @Observable
final class MediaPlayback {
    struct Tracks {
        let group: AVMediaSelectionGroup
        let options: [AVMediaSelectionOption]

        init?(_ group: AVMediaSelectionGroup?) {
            guard let group else { return nil }
            self.group = group
            options = group.options.filter(\.isPlayable)
            if options.isEmpty { return nil }
        }
    }

    let player = AVPlayer()
    private(set) var duration = 0.0
    private(set) var video: VideoFrames?
    var hasVideo: Bool { video != nil }
    private var pendingSeek: CMTime?
    @ObservationIgnored private var stepTask: Task<Void, Never>?
    @ObservationIgnored private var steps: [Bool] = []
    private(set) var audio: Tracks?
    private(set) var audioTrackID: CMPersistentTrackID?
    private(set) var subtitles: Tracks?
    private(set) var selection: AVMediaSelection?
    private(set) var ready = false
    private(set) var elapsed = 0.0
    private(set) var playing = false
    private(set) var speed: Float = 1

    /// Keep the loader and its authorized descriptor alive until the view
    /// leaves, even while playback is paused and there are no range requests.
    func run(read: LocalRead, name: String) async throws {
        let source = LocalMediaAsset(read: read, name: name)
        defer {
            stop()
            source.cancel()
        }
        let asset = source.asset
        let (playable, time) = try await asset.load(.isPlayable, .duration)
        guard playable, time.seconds.isFinite, time.seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
        duration = time.seconds
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            video = await VideoFrames(asset: asset, track: track, duration: time)
        }
        audio = Tracks(try await asset.loadMediaSelectionGroup(for: .audible))
        subtitles = Tracks(try await asset.loadMediaSelectionGroup(for: .legible))
        try Task.checkCancellation()
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        try await observe(item)
    }

    func stop() {
        cancelSteps()
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = false
        ready = false
        video?.cancel()
        video = nil
        pendingSeek = nil
        selection = nil
        audio = nil
        audioTrackID = nil
        subtitles = nil
    }

    private func observe(_ item: AVPlayerItem) async throws {
        // Coalesce callbacks and always take a fresh snapshot on the main
        // actor, including when paused. Never apply an old seek time.
        let (updates, changes) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let status = item.observe(\.status, options: [.initial, .new]) { _, _ in changes.yield() }
        let rate = player.observe(\.rate) { _, _ in changes.yield() }
        let time = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) {
            _ in changes.yield()
        }
        let center = NotificationCenter.default
        let tracks = center.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification,
                                        object: item, queue: .main) { _ in changes.yield() }
        let failure = center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                                         object: item, queue: .main) { _ in changes.finish() }
        defer {
            status.invalidate()
            rate.invalidate()
            player.removeTimeObserver(time)
            center.removeObserver(tracks)
            center.removeObserver(failure)
        }
        for await _ in updates {
            guard player.currentItem === item else { return }
            if item.status == .failed { throw item.error ?? CocoaError(.fileReadCorruptFile) }
            guard item.status == .readyToPlay else { continue }
            ready = true
            playing = player.rate != 0
            let current = player.currentTime().seconds
            if pendingSeek == nil, current.isFinite { elapsed = min(duration, max(0, current)) }
            selection = item.currentMediaSelection
            if !hasVideo {
                audioTrackID = item.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .audio }?.assetTrack?.trackID
            }
        }
        try Task.checkCancellation()
        throw CocoaError(.fileReadCorruptFile)
    }

    func toggle() {
        guard ready else { return }
        cancelSteps()
        if player.rate != 0 {
            player.pause()
        } else {
            if elapsed >= duration { seek(to: 0) }
            player.rate = speed
        }
    }

    func seek(to position: Double) {
        guard ready, position.isFinite else { return }
        cancelSteps()
        let time = CMTime(seconds: min(duration, max(0, position)), preferredTimescale: 600_000)
        seekExactly(to: video.map { min(time, $0.last) } ?? time)
    }

    private func seekExactly(to time: CMTime) {
        elapsed = time.seconds
        pendingSeek = time
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                if finished, self?.pendingSeek == time { self?.pendingSeek = nil }
            }
        }
    }

    func scrub(fraction: Double) {
        guard ready, fraction.isFinite else { return }
        player.pause()
        seek(to: duration * min(1, max(0, fraction)))
    }

    func step(forward: Bool) {
        guard ready, let video else { return }
        player.pause()
        steps.append(forward)
        guard stepTask == nil else { return }
        stepTask = Task {
            while let direction = steps.first {
                steps.removeFirst()
                let time = pendingSeek ?? player.currentTime()
                let target = await video.adjacent(to: time, forward: direction)
                guard !Task.isCancelled else { return }
                if let target { seekExactly(to: target) }
            }
            stepTask = nil
        }
    }

    private func cancelSteps() {
        stepTask?.cancel()
        stepTask = nil
        steps.removeAll()
    }

    func captureFrame() async throws -> VideoFrame {
        guard ready, let video else { throw ActionFailure.rejected("无法读取视频帧。") }
        player.pause()
        await stepTask?.value
        try Task.checkCancellation()
        guard self.video === video else { throw CancellationError() }
        let time = pendingSeek ?? player.currentTime()
        let frame = try await video.capture(at: time)
        try Task.checkCancellation()
        guard self.video === video else { throw CancellationError() }
        return frame
    }

    func changeSpeed(_ speed: Float) {
        self.speed = speed
        if player.rate != 0 { player.rate = speed }
    }

    func select(_ option: AVMediaSelectionOption?, in tracks: Tracks) {
        player.currentItem?.select(option, in: tracks.group)
    }
}
#endif
