import Foundation
import Observation

/// One per list. Only thumbnail cells and icon cache misses observe this range.
@MainActor @Observable
final class ListIconSchedule {
    private(set) var eligible = 0..<0
    @ObservationIgnored private var visible = 0..<0
    @ObservationIgnored private var lastMove: TimeInterval?
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var deadline = ContinuousClock.now

    func reset() {
        settle?.cancel()
        settle = nil
        lastMove = nil
        visible = 0..<0
        eligible = 0..<0
    }

    func update(_ rows: Range<Int>, now: TimeInterval) {
        guard !rows.isEmpty else { return reset() }
        let distance = abs(rows.lowerBound - visible.lowerBound)
        visible = rows
        if distance == 0, lastMove != nil {
            // Resizing or repeating a layout must not end a fast scroll.
            if settle == nil, eligible != rows { eligible = rows }
            return
        }
        defer { lastMove = now }
        let elapsed = lastMove.map { max(0.001, now - $0) }
        // Defer when a row will cross the viewport in under 180 ms. Require
        // 300 ms to resume so jitter around the threshold doesn't restart work.
        let threshold = settle == nil ? 0.18 : 0.30
        let fast = elapsed.map { distance >= rows.count || Double(distance) * threshold > Double(rows.count) * $0 }
            ?? false
        guard fast else {
            settle?.cancel()
            settle = nil
            eligible = rows
            return
        }
        // Keep one sleeper for the burst, even if every frame moves the clip.
        deadline = .now + .milliseconds(120)
        guard settle == nil else { return }
        if !eligible.isEmpty { eligible = 0..<0 }
        settle = Task { [weak self] in
            while let until = self?.deadline, until > .now {
                do { try await Task.sleep(until: until, clock: .continuous) }
                catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            eligible = visible
            settle = nil
        }
    }
}
