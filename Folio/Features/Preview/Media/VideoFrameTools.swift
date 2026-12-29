#if os(macOS)
import SwiftUI

struct VideoFrameTools: View {
    let playback: MediaPlayback
    let video: VideoFrames
    let name: String
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    @State private var thumbnails: [Int: CGImage] = [:]
    @State private var capture: Task<Void, Never>?
    @State private var frame: VideoFrame?
    @State private var failure: String?
    private let count = 8

    var body: some View {
        HStack(spacing: 8) {
            stepButton(forward: false)
            filmstrip
            stepButton(forward: true)
            Button("导出当前帧…", systemImage: "camera") {
                capture = Task {
                    defer { capture = nil }
                    do {
                        frame = try await playback.captureFrame()
                    } catch {
                        if !Task.isCancelled { failure = error.localizedDescription }
                    }
                }
            }
            .disabled(capture != nil)
            .help("导出当前帧…")
            .accessibilityIdentifier("videoCapture")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .onDisappear { capture?.cancel() }
        .sheet(item: $frame) { frame in
            VideoExportSheet(frame: frame, reference: reference, localFiles: localFiles,
                             name: (name as NSString).deletingPathExtension + " - " + String(format: "%.3fs", frame.time.seconds))
        }
        .alert("无法截取当前帧", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("好") {} } message: { Text(failure ?? "") }
    }

    private func stepButton(forward: Bool) -> some View {
        let title = forward ? "下一帧" : "上一帧"
        return Button(title, systemImage: forward ? "forward.frame.fill" : "backward.frame.fill") {
            playback.step(forward: forward)
        }
        .disabled(!video.canStep)
        .help(video.canStep ? title : "此视频不支持逐帧定位")
        .accessibilityIdentifier(forward ? "videoNextFrame" : "videoPreviousFrame")
    }

    private var filmstrip: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    Color.secondary.opacity(0.15)
                        .overlay {
                            if let thumbnail = thumbnails[index] {
                                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                            }
                        }
                        .clipped()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .leading) {
                Capsule().fill(.white).frame(width: 3).shadow(radius: 1)
                    .offset(x: max(0, width - 3) * min(1, playback.elapsed / max(0.001, video.last.seconds)))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                playback.scrub(fraction: event.location.x / width)
            })
        }
        .frame(minWidth: 48).frame(height: 28)
        .task { await video.thumbnails(count: count) { thumbnails[$0] = $1 } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(format: "视频预览条，%.3f 秒", playback.elapsed)))
        .accessibilityAdjustableAction { direction in
            playback.step(forward: direction == .increment)
        }
        .accessibilityIdentifier("videoFilmstrip")
    }
}

private struct VideoExportSheet: View {
    let frame: VideoFrame
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    @State var name: String
    @State private var submitting = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text("导出当前帧").font(.headline)
            Image(decorative: frame.image, scale: 1)
                .resizable().scaledToFit().frame(height: 160)
            HStack {
                TextField("文件名", text: $name)
                    .accessibilityIdentifier("videoExportName")
                Text("." + frame.suffix)
            }
            Text("保存到视频所在文件夹。同名冲突可在任务队列中处理。")
                .font(.caption).foregroundStyle(.secondary)
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("导出") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("videoExportSubmit")
            }
        }
        .frame(width: 380)
        .padding()
        .background(CreationEditorKeys())
        .disabled(submitting)
        .interactiveDismissDisabled(submitting)
    }

    private func submit() {
        guard !submitting else { return }
        submitting = true
        Task {
            defer { submitting = false }
            do {
                _ = try await frame.submit(name: name, beside: reference, using: localFiles)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
#endif
