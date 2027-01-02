import Foundation
import os

final class CancellationFlag: Sendable {
    private let cancelled = OSAllocatedUnfairLock<Bool>(initialState: false)

    func cancel() {
        cancelled.withLock { $0 = true }
    }

    var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    func check() throws {
        if isCancelled || Task.isCancelled {
            throw CancellationError()
        }
    }
}

enum BackgroundIO {
    static let ioQueue = DispatchQueue(
        label: "cn.bixlab.Folio.background-io",
        qos: .userInitiated,
        attributes: .concurrent
    )
    static let searchQueue = DispatchQueue(
        label: "cn.bixlab.Folio.search-io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    static func run<T: Sendable>(
        on queue: DispatchQueue = ioQueue,
        _ work: @escaping @Sendable (CancellationFlag) throws -> T
    ) async throws -> T {
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if flag.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    do {
                        let value = try work(flag)
                        if flag.isCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(returning: value)
                        }
                    } catch {
                        if flag.isCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }
}
