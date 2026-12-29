#if os(macOS)
import Foundation

/// Bound both outstanding local descriptors and concurrent bitmap decodes.
/// A cancelled owner keeps its slot until its operation actually returns.
@MainActor
final class ThumbnailSlots {
    typealias Priority = ThumbnailPriority

    private struct Waiter {
        let id: UUID
        let priority: Priority
        let continuation: CheckedContinuation<Void, Error>
    }

    private var available = 2
    private var waiting: [Waiter] = []
    var pending: Int { waiting.count }

    func run<T: Sendable>(priority: Priority, _ operation: @MainActor () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if available > 0 {
            available -= 1
        } else {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let next = Waiter(id: id, priority: priority, continuation: continuation)
                    // Thumbnail priorities are visible (0), nearby (1), offscreen (2).
                    let index = waiting.firstIndex { $0.priority.rawValue > priority.rawValue } ?? waiting.endIndex
                    waiting.insert(next, at: index)
                }
            } onCancel: {
                Task { @MainActor in
                    guard let index = self.waiting.firstIndex(where: { $0.id == id }) else { return }
                    self.waiting.remove(at: index).continuation.resume(throwing: CancellationError())
                }
            }
        }
        defer {
            if waiting.isEmpty { available += 1 }
            else { waiting.removeFirst().continuation.resume() }
        }
        try Task.checkCancellation()
        return try await operation()
    }
}
#endif
