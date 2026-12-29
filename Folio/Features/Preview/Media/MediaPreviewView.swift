#if os(macOS)
import AVFoundation
import SwiftUI

struct MediaPreviewView: View {
    let name: String
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    @State private var playback: MediaPlayback?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            if let playback, playback.ready {
                MediaControls(name: name, playback: playback, reference: reference, localFiles: localFiles)
            } else if failed {
                Label("无法播放此媒体", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("mediaUnavailable")
            } else {
                ProgressView("正在载入媒体…").controlSize(.small)
            }
        }
        .task {
            failed = false
            do {
                try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
                    let session = MediaPlayback()
                    playback = session
                    try await session.run(read: read, name: name)
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear { playback?.stop() }
    }
}

private struct MediaControls: View {
    let name: String
    let playback: MediaPlayback
    let reference: SavedResource
    let localFiles: LocalDirectorySource

    var body: some View {
        VStack(spacing: 6) {
            if let video = playback.video {
                MediaPlayerView(player: playback.player)
                    .accessibilityIdentifier("mediaVideo")
                VideoFrameTools(playback: playback, video: video, name: name, reference: reference, localFiles: localFiles)
            } else if let asset = playback.player.currentItem?.asset as? AVURLAsset {
                AudioDetailsView(name: name, playback: playback, asset: asset)
            }
            ViewThatFits(in: .horizontal) {
                HStack { transport; options }
                VStack { transport; options }
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
    }

    private var transport: some View {
        HStack(spacing: 6) {
            Button(playback.playing ? "暂停" : "播放", systemImage: playback.playing ? "pause.fill" : "play.fill") {
                playback.toggle()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityIdentifier(playback.playing ? "mediaPause" : "mediaPlay")
            Slider(value: Binding(get: { playback.elapsed }, set: playback.seek), in: 0...playback.duration)
                .frame(minWidth: 48)
                .accessibilityLabel("进度")
                .accessibilityIdentifier("mediaProgress")
            Text("\(timestamp(playback.elapsed)) / \(timestamp(playback.duration))")
                .font(.caption.monospacedDigit())
                .fixedSize()
                .accessibilityIdentifier("mediaTime")
        }
    }

    private var options: some View {
        HStack(spacing: 6) {
            Menu("\(playback.speed.formatted())×") {
                ForEach([Float(0.5), 1, 1.25, 1.5, 2], id: \.self) { rate in
                    Button("\(rate.formatted())×") { playback.changeSpeed(rate) }
                }
            }
            .help("播放速度")
            .accessibilityIdentifier("mediaSpeed")
            if let audio = playback.audio {
                trackMenu("音轨", tracks: audio, identifier: "mediaAudio")
            }
            if let subtitles = playback.subtitles {
                trackMenu("字幕", tracks: subtitles, identifier: "mediaSubtitles", canDisable: true)
            }
        }
        .fixedSize()
    }

    private func trackMenu(_ title: String, tracks: MediaPlayback.Tracks, identifier: String,
                           canDisable: Bool = false) -> some View {
        let selected = playback.selection?.selectedMediaOption(in: tracks.group)
        let locale = Locale(identifier: "zh-Hans")
        let choice = Binding(get: { selected }, set: { playback.select($0, in: tracks) })
        return Menu(title) {
            Picker(title, selection: choice) {
                if canDisable, tracks.group.allowsEmptySelection {
                    Text("关闭").tag(AVMediaSelectionOption?.none)
                }
                ForEach(tracks.options, id: \.self) { option in
                    Text(option.displayName(with: locale)).tag(Optional(option))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .help(selected?.displayName(with: locale) ?? title)
        .accessibilityValue(selected?.displayName(with: locale) ?? "关闭")
        .accessibilityIdentifier(identifier)
    }

    private func timestamp(_ seconds: Double) -> String {
        let time = Int(seconds)
        return time >= 3600 ? String(format: "%d:%02d:%02d", time / 3600, time / 60 % 60, time % 60)
                            : String(format: "%d:%02d", time / 60, time % 60)
    }
}
#endif
