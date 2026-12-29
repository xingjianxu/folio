#if os(macOS)
import Foundation
import Testing
@testable import Folio

@MainActor
struct ThumbnailSlotsTests {
    @Test func cancelledWorkDrainsBeforeVisibleRowsPassNeighbors() async throws {
        let slots = ThumbnailSlots()
        var blocked: [Int: CheckedContinuation<Void, Never>] = [:]
        var order: [Int] = []
        func submit(_ id: Int, _ priority: ThumbnailSlots.Priority) -> Task<Void, Error> {
            Task { @MainActor in
                try await slots.run(priority: priority) {
                    order.append(id)
                    if id <= 2 {
                        await withCheckedContinuation { blocked[id] = $0 }
                        try Task.checkCancellation()
                    }
                }
            }
        }
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
            try #require(condition())
        }
        defer { for waiter in blocked.values { waiter.resume() } }
        let first = submit(1, .visible)
        let second = submit(2, .visible)
        try await waitUntil { blocked.count == 2 }
        order.removeAll()
        first.cancel()
        let nearby = submit(3, .nearby)
        try await waitUntil { slots.pending == 1 }
        let old = submit(4, .visible)
        try await waitUntil { slots.pending == 2 }
        let landing = submit(5, .visible)
        try await waitUntil { slots.pending == 3 }
        old.cancel()
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(order.isEmpty)
        #expect(slots.pending == 2)
        blocked.removeValue(forKey: 1)?.resume()
        await #expect(throws: CancellationError.self) { try await first.value }
        try await landing.value
        try await nearby.value
        #expect(order == [5, 3])
        blocked.removeValue(forKey: 2)?.resume()
        try await second.value
        #expect(slots.pending == 0)
    }
}
#endif
