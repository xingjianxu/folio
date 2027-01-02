#if os(macOS)
import Accelerate
import AVFoundation

struct AudioTags: Sendable {
    let title: String?
    let artist: String?
    let album: String?

    @concurrent
    static func read(_ asset: AVURLAsset) async -> Self {
        // WAV INFO entries can have common keys but be absent from commonMetadata.
        let items = (try? await asset.load(.metadata)) ?? []
        func text(_ key: AVMetadataKey) async -> String? {
            guard let item = items.first(where: { $0.commonKey == key }),
                  let value = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return String(value.prefix(256))
        }
        return await Self(title: text(.commonKeyTitle), artist: text(.commonKeyArtist), album: text(.commonKeyAlbumName))
    }
}

struct AudioAnalysis: Sendable {
    let sampleRate: Double
    let channels: Int
    let peaks: [Float]
    let power: [Float]

    var dominantFrequency: Double? {
        guard let index = power.indices.dropFirst().max(by: { power[$0] < power[$1] }),
              power[index] > 0 else { return nil }
        return Double(index) * sampleRate / Double(power.count * 2)
    }

    @concurrent
    static func read(_ asset: AVURLAsset, trackID: CMPersistentTrackID?, duration: Double,
                     progress: @MainActor @Sendable (Self) -> Void) async throws -> Self {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first(where: { trackID == nil || $0.trackID == trackID }),
              duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CocoaError(.fileReadUnsupportedScheme) }
        defer { reader.cancelReading() }
        let analyzer = AudioAnalyzer(duration: duration)
        if #available(macOS 27, *) {
            let provider = reader.outputProvider(for: output)
            try reader.start()
            while let sample = try await provider.next() {
                try Task.checkCancellation()
                try sample.withUnsafeSampleBuffer { try analyzer.consume($0) }
                if let update = analyzer.progress() { await progress(update) }
            }
        } else {
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                try analyzer.consume(sample)
                if let update = analyzer.progress() { await progress(update) }
            }
            guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        }
        try Task.checkCancellation()
        return try analyzer.finish()
    }
}

/// Retain one tapered transform window per channel and two fixed-size summaries.
/// Combining per-channel power avoids cancellation for out-of-phase stereo.
private final class AudioAnalyzer {
    private static let length = 2048
    private let duration: Double
    private var peaks = [Float](repeating: 0, count: 640)
    private var power = [Float](repeating: 0, count: length / 2)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: length, isHalfWindow: false)
    private static let logLength: vDSP_Length = 11
    private let transform = vDSP_create_fftsetup(logLength, FFTRadix(kFFTRadix2))
    private let zero = [Float](repeating: 0, count: length)
    private var even = [Float](repeating: 0, count: length / 2)
    private var odd = [Float](repeating: 0, count: length / 2)
    private var magnitudes = [Float](repeating: 0, count: length / 2)
    private var samples: [[Float]] = []
    private var filled = 0
    private var rate = 0.0
    private var processed = 0
    private var nextUpdate = 1

    init(duration: Double) {
        self.duration = duration
    }

    deinit {
        if let transform { vDSP_destroy_fftsetup(transform) }
    }

    func consume(_ buffer: CMSampleBuffer) throws {
        guard buffer.numSamples > 0 else { return }
        let start = buffer.presentationTimeStamp.seconds
        guard let format = buffer.formatDescription?.audioStreamBasicDescription,
              format.mSampleRate.isFinite, format.mSampleRate > 0,
              (1...32).contains(format.mChannelsPerFrame), start.isFinite, transform != nil
        else { throw CocoaError(.fileReadCorruptFile) }
        let channels = Int(format.mChannelsPerFrame)
        if samples.isEmpty {
            rate = format.mSampleRate
            samples = Array(repeating: zero, count: channels)
        }
        guard rate == format.mSampleRate, samples.count == channels else { throw CocoaError(.fileReadCorruptFile) }
        try buffer.withAudioBufferList { list, _ in
            guard list.count == 1, let data = list[0].mData,
                  buffer.numSamples <= Int(list[0].mDataByteSize) / MemoryLayout<Float>.size / channels
            else { throw CocoaError(.fileReadCorruptFile) }
            let pcm = data.assumingMemoryBound(to: Float.self)
            processed += buffer.numSamples
            let framesPerPoint = duration * rate / Double(peaks.count)
            var frame = 0
            while frame < buffer.numSamples {
                let position = max(0, min(Double(peaks.count - 1), (start * rate + Double(frame)) / framesPerPoint))
                let index = Int(position)
                let remaining = Double(buffer.numSamples - frame)
                let count = Int(min(remaining, max(1, ceil((Double(index + 1) - position) * framesPerPoint))))
                var peak: Float = 0
                vDSP_maxmgv(pcm + frame * channels, 1, &peak, vDSP_Length(count * channels))
                peaks[index] = max(peaks[index], min(1, peak))
                frame += count
            }

            frame = 0
            while frame < buffer.numSamples {
                let count = min(Self.length - filled, buffer.numSamples - frame)
                for channel in samples.indices {
                    window.withUnsafeBufferPointer { taper in
                        samples[channel].withUnsafeMutableBufferPointer { target in
                            vDSP_vmul(pcm + frame * channels + channel, channels, taper.baseAddress! + filled, 1,
                                      target.baseAddress! + filled, 1, vDSP_Length(count))
                        }
                    }
                }
                filled += count
                if filled == Self.length { accumulate() }
                frame += count
            }
        }
    }

    private func accumulate() {
        guard let transform else { return }
        let binCount = vDSP_Length(power.count)
        for channel in samples.indices {
            if filled < Self.length {
                samples[channel].replaceSubrange(filled..., with: zero[filled...])
            }
            samples[channel].withUnsafeBufferPointer { signal in
                even.withUnsafeMutableBufferPointer { even in
                    odd.withUnsafeMutableBufferPointer { odd in
                        var spectrum = DSPSplitComplex(realp: even.baseAddress!, imagp: odd.baseAddress!)
                        // The real FFT expects even and odd time samples in separate arrays.
                        signal.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Int(binCount)) {
                            vDSP_ctoz($0, 2, &spectrum, 1, binCount)
                        }
                        vDSP_fft_zrip(transform, &spectrum, 1, Self.logLength, FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&spectrum, 1, &magnitudes, 1, binCount)
                        // Accelerate stores the Nyquist bin alongside DC.
                        magnitudes[0] = even[0] * even[0]
                    }
                }
            }
            power.withUnsafeMutableBufferPointer { total in
                vDSP_vadd(total.baseAddress!, 1, magnitudes, 1, total.baseAddress!, 1, binCount)
            }
        }
        filled = 0
    }

    private var summary: AudioAnalysis {
        AudioAnalysis(sampleRate: rate, channels: samples.count, peaks: peaks, power: power)
    }

    func progress() -> AudioAnalysis? {
        // Send bounded snapshots even for hours of PCM, including silence.
        guard rate > 0, nextUpdate < 20,
              Double(processed) >= Double(nextUpdate) * duration * rate / 20 else { return nil }
        nextUpdate += 1
        return summary
    }

    func finish() throws -> AudioAnalysis {
        guard !samples.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        if filled > 0 { accumulate() }
        return summary
    }
}
#endif
