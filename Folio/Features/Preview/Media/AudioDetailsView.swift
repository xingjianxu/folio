#if os(macOS)
import AVFoundation
import SwiftUI

struct AudioDetailsView: View {
    let name: String
    let playback: MediaPlayback
    let asset: AVURLAsset
    @State private var tags: AudioTags?
    @State private var analysis: AudioAnalysis?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 5) {
            Text(tags?.title ?? name).font(.headline).lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("audioTitle")
            let credits = [tags?.artist, tags?.album].compactMap { $0 }.joined(separator: " · ")
            if !credits.isEmpty {
                Text(credits).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(credits)
                    .accessibilityIdentifier("audioCredits")
            }
            if let analysis {
                waveform(analysis)
                spectrum(analysis)
            } else if loading {
                ProgressView("正在分析音频…").controlSize(.small)
            } else {
                Label("无法分析音频", systemImage: "waveform")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .task { tags = await AudioTags.read(asset) }
        .task(id: playback.audioTrackID) {
            loading = true
            analysis = nil
            do {
                let result = try await AudioAnalysis.read(asset, trackID: playback.audioTrackID,
                                                          duration: playback.duration) { partial in
                    if !Task.isCancelled { analysis = partial }
                }
                try Task.checkCancellation()
                analysis = result
            } catch {
                guard !Task.isCancelled else { return }
                analysis = nil
            }
            loading = false
        }
    }

    private func waveform(_ analysis: AudioAnalysis) -> some View {
        GeometryReader { proxy in
            let fraction = playback.elapsed / playback.duration
            Canvas { context, size in
                let width = size.width / CGFloat(analysis.peaks.count)
                var played = Path()
                var remaining = Path()
                let boundary = size.width * fraction
                for (index, peak) in analysis.peaks.enumerated() {
                    let x = width * CGFloat(index)
                    let height = max(1, CGFloat(peak) * size.height)
                    let rect = CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
                    if x < boundary { played.addRect(rect) }
                    else { remaining.addRect(rect) }
                }
                played.addRect(CGRect(x: max(0, size.width - 2) * fraction, y: 0, width: 2, height: size.height))
                context.fill(remaining, with: .color(.secondary))
                context.fill(played, with: .color(.accentColor))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                playback.scrub(fraction: event.location.x / proxy.size.width)
            })
        }
        .frame(minHeight: 20, maxHeight: 112)
        .help("拖动波形定位")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(format: "音频波形，%.3f 秒", playback.elapsed)))
        .accessibilityAdjustableAction { direction in
            playback.seek(to: playback.elapsed + (direction == .increment ? 1 : -1))
        }
        .accessibilityIdentifier("audioWaveform")
    }

    private func spectrum(_ analysis: AudioAnalysis) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text("频谱")
                if let frequency = analysis.dominantFrequency {
                    Text(verbatim: String(format: "峰值 %.0f Hz", frequency))
                        .accessibilityIdentifier("audioPeak")
                }
                if loading { ProgressView().controlSize(.mini) }
                Spacer(minLength: 0)
                Text(verbatim: String(format: "%.1f kHz · %d 声道", analysis.sampleRate / 1000, analysis.channels))
            }
            .lineLimit(1)
            Canvas { context, size in
                let maximum = analysis.power.dropFirst().max() ?? 0
                guard maximum > 0 else { return }
                let count = min(128, max(1, Int(size.width / 4)))
                let width = size.width / CGFloat(count)
                var bars = Path()
                for index in 0..<count {
                    let start = max(1, index * analysis.power.count / count)
                    let end = (index + 1) * analysis.power.count / count
                    let power = analysis.power[start..<end].max() ?? 0
                    guard power > 0 else { continue }
                    // Display the loudest bin per column over a relative 72 dB range.
                    let height = size.height * max(0, 1 + CGFloat(10 * log10(power / maximum)) / 72)
                    let rect = CGRect(x: CGFloat(index) * width, y: size.height - height,
                                      width: max(1, width - 1), height: height)
                    bars.addRect(rect)
                }
                context.fill(bars, with: .color(.accentColor))
            }
            .frame(minHeight: 12, maxHeight: 72)
            .overlay(alignment: .bottom) { Divider() }
            HStack {
                Text("0 Hz")
                Spacer()
                Text(verbatim: String(format: "%.1f kHz", analysis.sampleRate / 2000))
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}
#endif
