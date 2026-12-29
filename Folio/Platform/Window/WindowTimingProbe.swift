#if DEBUG && os(macOS)
import SwiftUI

/// The isolated test opens one window at a time. Measure the first AppKit
/// draw pass containing the shell and the first containing a recent file.
/// Neither timestamp measures GPU presentation or XCTest's launch latency.
struct WindowTimingProbe: NSViewRepresentable {
    enum Mark { case shell, recent }
    let mark: Mark
    @Environment(\.tabWindow) private var tabWindow

    private static let output: URL? = {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-FolioTestWindowTiming"),
              let path = process.environment["FOLIO_TEST_DATA_DIR"], path.hasPrefix("/") else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }()

    static var enabled: Bool { output != nil }

    private struct Sample {
        var window: UUID?
        let start = ProcessInfo.processInfo.systemUptime
        var shell: Double?
        var recent: Double?
    }
    private static var pending: Sample?

    static func begin(window: UUID? = nil) {
        if enabled { pending = Sample(window: window) }
    }

    private static func record(_ mark: Mark, in window: UUID) {
        guard let output, var sample = pending, sample.window == nil || sample.window == window else { return }
        sample.window = window
        let elapsed = (ProcessInfo.processInfo.systemUptime - sample.start) * 1_000
        switch mark {
        case .shell: if sample.shell == nil { sample.shell = elapsed }
        case .recent: if sample.recent == nil { sample.recent = elapsed }
        }
        guard let shell = sample.shell, let recent = sample.recent else {
            pending = sample
            return
        }
        pending = nil
        Task.detached {
            do {
                let data = try JSONEncoder().encode(["shell": shell, "recent": recent])
                try data.write(to: output.appending(path: "window-timing.json"), options: .atomic)
            } catch {
                NSLog("Window timing probe failed: %@", error.localizedDescription)
            }
        }
    }

    final class Anchor: NSView {
        var report: (() -> Void)?
        override func draw(_ dirtyRect: NSRect) {
            if window != nil, !bounds.isEmpty {
                report?()
                report = nil
            }
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        if let id = tabWindow?.id {
            view.report = { [mark] in WindowTimingProbe.record(mark, in: id) }
        }
        return view
    }

    func updateNSView(_ nsView: Anchor, context: Context) {}
}
#endif
