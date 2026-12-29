import Foundation
import Observation

/// One delay per list, independent of selection. No file work starts until
/// the overlay is presented. A late exit from a previous row is harmless.
@MainActor @Observable
final class HoverPreviewSession {
    struct Presentation: Identifiable {
        let id = UUID()
        let item: BrowserItem
        let point: CGPoint
    }

    private(set) var presentation: Presentation?
    @ObservationIgnored private var pending: Presentation?
    @ObservationIgnored private var timer: Task<Void, Never>?
    private let delay: Duration

    init(delay: Duration = .milliseconds(600)) {
        self.delay = delay
    }

    func move(over item: BrowserItem, at point: CGPoint) {
        if let previous = pending, previous.item.id == item.id,
           previous.item.resource == item.resource,
           presentation != nil || (abs(previous.point.x - point.x) < 4 && abs(previous.point.y - point.y) < 4) {
            return
        }
        cancel()
        let target = Presentation(item: item, point: point)
        pending = target
        timer = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.presentation = target
        }
    }

    func leave(_ item: BrowserItem) {
        guard pending?.item.id == item.id, pending?.item.resource == item.resource else { return }
        cancel()
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        pending = nil
        if presentation != nil { presentation = nil }
    }
}
