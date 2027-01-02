#if os(macOS)
import Foundation

/// Bound both outstanding local descriptors and concurrent bitmap decodes.
/// A cancelled owner keeps its slot until its operation actually returns.
@MainActor
final class ThumbnailSlots {
    typealias Priority = ThumbnailPriority

    private struct Waiter {
        let id: UUID
        var priority: Priority
        let request: LocalThumbnailRequest?
        let continuation: CheckedContinuation<Void, Error>
    }

    private var available: Int
    private var waiting: [Waiter] = []
    var pending: Int { waiting.count }

    init(capacity: Int = 2) {
        available = capacity
    }

    func promote(_ request: LocalThumbnailRequest, to priority: Priority) {
        guard let index = waiting.firstIndex(where: { $0.request == request && $0.priority.rawValue > priority.rawValue })
        else { return }
        var waiter = waiting.remove(at: index)
        waiter.priority = priority
        insert(waiter)
    }

    private func insert(_ waiter: Waiter) {
        let index = waiting.firstIndex { $0.priority.rawValue > waiter.priority.rawValue } ?? waiting.endIndex
        waiting.insert(waiter, at: index)
    }

    func run<T: Sendable>(priority: Priority, request: LocalThumbnailRequest? = nil, _ operation: @MainActor () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if available > 0 {
            available -= 1
        } else {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    insert(Waiter(id: id, priority: priority, request: request, continuation: continuation))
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
