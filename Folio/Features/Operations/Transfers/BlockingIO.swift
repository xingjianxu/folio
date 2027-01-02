import Darwin
import Foundation
import os

/// Thread-safe cancellation token shared between a Swift `Task` and a blocking
/// worker closure running on `BoundedBlockingExecutor`.
final class BlockingCancellationToken: @unchecked Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    func cancel() {
        cancelled.withLock { $0 = true }
    }
}

/// Concurrent Dispatch-backed executor with a strict cap on active worker threads.
/// Pending items sit in a FIFO queue and can be cancelled before occupying a worker thread.
final class BoundedBlockingExecutor: @unchecked Sendable {
    private struct PendingItem {
        let id: UUID
        let run: @Sendable () -> Void
        let cancelBeforeStart: @Sendable () -> Void
    }

    private struct State {
        var running = 0
        var pending: [PendingItem] = []
    }

    static let transfer = BoundedBlockingExecutor(
        label: "cn.bixlab.Folio.blockingIO.transfer",
        maxConcurrency: 8
    )
    static let archiveWrite = BoundedBlockingExecutor(
        label: "cn.bixlab.Folio.blockingIO.archiveWrite",
        maxConcurrency: 4
    )
    static let archiveRead = BoundedBlockingExecutor(
        label: "cn.bixlab.Folio.blockingIO.archiveRead",
        maxConcurrency: 4
    )

    private let queue: DispatchQueue
    private let maxConcurrency: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(label: String, maxConcurrency: Int, qos: DispatchQoS = .userInitiated) {
        precondition(maxConcurrency > 0)
        self.queue = DispatchQueue(label: label, qos: qos, attributes: .concurrent)
        self.maxConcurrency = maxConcurrency
    }

    func submit(id: UUID, run: @escaping @Sendable () -> Void, cancelBeforeStart: @escaping @Sendable () -> Void) {
        let shouldStartNow = state.withLock { state -> Bool in
            if state.running < maxConcurrency {
                state.running += 1
                return true
            }
            state.pending.append(PendingItem(id: id, run: run, cancelBeforeStart: cancelBeforeStart))
            return false
        }
        if shouldStartNow {
            dispatch(run)
        }
    }

    func cancelPending(id: UUID) {
        let cancelled = state.withLock { state -> PendingItem? in
            guard let index = state.pending.firstIndex(where: { $0.id == id }) else { return nil }
            return state.pending.remove(at: index)
        }
        cancelled?.cancelBeforeStart()
    }

    private func dispatch(_ work: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            work()
            self.finishOne()
        }
    }

    private func finishOne() {
        let next = state.withLock { state -> (@Sendable () -> Void)? in
            if !state.pending.isEmpty {
                return state.pending.removeFirst().run
            }
            state.running = max(0, state.running - 1)
            return nil
        }
        if let next {
            dispatch(next)
        }
    }
}

/// Shared bounded blocking I/O pools keeping POSIX, hashing, and 7-Zip calls
/// off the Swift Concurrency cooperative thread pool.
enum BlockingIO {
    static var transfer: BoundedBlockingExecutor { BoundedBlockingExecutor.transfer }
    static var archiveWrite: BoundedBlockingExecutor { BoundedBlockingExecutor.archiveWrite }
    static var archiveRead: BoundedBlockingExecutor { BoundedBlockingExecutor.archiveRead }

    private static let cancellationKey: pthread_key_t = {
        var key = pthread_key_t()
        pthread_key_create(&key, nil)
        return key
    }()

    /// Reads the active worker thread's `BlockingCancellationToken`, falling back to
    /// `Task.isCancelled` when invoked synchronously inside a Swift task or test.
    static var isCancelled: Bool {
        if let pointer = pthread_getspecific(cancellationKey) {
            return Unmanaged<BlockingCancellationToken>.fromOpaque(pointer).takeUnretainedValue().isCancelled
        }
        return Task.isCancelled
    }

    static func checkCancellation() throws {
        if isCancelled {
            throw CancellationError()
        }
    }

    static func run<T: Sendable>(
        queue: BoundedBlockingExecutor = .transfer,
        onCancel: (@Sendable () -> Void)? = nil,
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let token = BlockingCancellationToken()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.submit(
                    id: id,
                    run: {
                        let previous = pthread_getspecific(cancellationKey)
                        pthread_setspecific(cancellationKey, Unmanaged.passUnretained(token).toOpaque())
                        defer { pthread_setspecific(cancellationKey, previous) }
                        do {
                            if token.isCancelled {
                                throw CancellationError()
                            }
                            let value = try work()
                            continuation.resume(returning: value)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    },
                    cancelBeforeStart: {
                        continuation.resume(throwing: CancellationError())
                    }
                )
                if token.isCancelled {
                    queue.cancelPending(id: id)
                }
            }
        } onCancel: {
            token.cancel()
            onCancel?()
            queue.cancelPending(id: id)
        }
    }

    /// Runs a non-throwing blocking operation without touching the cooperative pool.
    static func run<T: Sendable>(
        queue: BoundedBlockingExecutor = .transfer,
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            queue.submit(
                id: UUID(),
                run: {
                    continuation.resume(returning: work())
                },
                cancelBeforeStart: {
                    continuation.resume(returning: work())
                }
            )
        }
    }

    /// Runs a non-throwing blocking cleanup step without touching the cooperative pool.
    static func runNoThrow(
        queue: BoundedBlockingExecutor = .transfer,
        _ work: @escaping @Sendable () -> Void
    ) async {
        await withCheckedContinuation { continuation in
            queue.submit(
                id: UUID(),
                run: {
                    work()
                    continuation.resume()
                },
                cancelBeforeStart: {
                    continuation.resume()
                }
            )
        }
    }
}

/// Single-slot coalescing progress relay from blocking I/O callbacks to an async actor.
/// Never spawns an unstructured `Task` per callback.
final class ProgressRelay: @unchecked Sendable {
    private let continuation: AsyncStream<UInt64>.Continuation
    private let consumer: OSAllocatedUnfairLock<Task<Void, Never>?>

    init(deliver: @escaping @Sendable (UInt64) async -> Void) {
        let (stream, continuation) = AsyncStream.makeStream(
            of: UInt64.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        self.continuation = continuation
        self.consumer = OSAllocatedUnfairLock(initialState: nil)
        let task = Task {
            for await bytes in stream {
                await deliver(bytes)
            }
        }
        self.consumer.withLock { $0 = task }
    }

    func yield(_ bytes: UInt64) {
        continuation.yield(bytes)
    }

    func finish() async {
        continuation.finish()
        let task = consumer.withLock { state -> Task<Void, Never>? in
            let current = state
            state = nil
            return current
        }
        await task?.value
    }
}

/// Reusable POSIX read/write helpers honoring `EINTR` and cooperative cancellation.
enum POSIXIO {
    static func readFull(
        fd: Int32,
        buffer: inout [UInt8],
        count: Int,
        isCancelled: () -> Bool = { BlockingIO.isCancelled }
    ) throws -> Int {
        var total = 0
        while total < count {
            if isCancelled() { throw CancellationError() }
            let n = buffer.withUnsafeMutableBytes { ptr -> Int in
                let base = ptr.baseAddress!.advanced(by: total)
                return Darwin.read(fd, base, count - total)
            }
            if n > 0 {
                total += n
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw LocalFiles.error()
            }
        }
        return total
    }

    static func writeAll(
        fd: Int32,
        buffer: UnsafeRawBufferPointer,
        isCancelled: () -> Bool = { BlockingIO.isCancelled }
    ) throws {
        guard let base = buffer.baseAddress, buffer.count > 0 else { return }
        var total = 0
        while total < buffer.count {
            if isCancelled() { throw CancellationError() }
            let n = Darwin.write(fd, base.advanced(by: total), buffer.count - total)
            if n > 0 {
                total += n
            } else if n == 0 {
                throw DirectoryFailure(.io)
            } else if errno == EINTR {
                continue
            } else {
                throw LocalFiles.error()
            }
        }
    }
}
