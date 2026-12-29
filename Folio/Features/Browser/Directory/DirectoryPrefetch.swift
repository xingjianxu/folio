import Foundation

/// One queue per pane. Only viewport changes transfer ownership of a read.
/// Replacing or requerying the listing retires even identical offsets.
final class DirectoryPrefetch: Equatable {
    static func == (lhs: DirectoryPrefetch, rhs: DirectoryPrefetch) -> Bool { lhs === rhs }

    private final class Read {
        var task: Task<Void, Never>?
        var result: Result<[BrowserItem], Error>?
    }

    private var plan: DirectoryWindow.Plan?
    private var lastScroll: TimeInterval?
    private var motion = (delta: 0, elapsed: 0.0)
    private var latency: TimeInterval = 0.05
    private var reads: [Int: Read] = [:]
    private var running = 0
    private var wake: AsyncStream<Void>.Continuation?
    private var owner: UUID?

    func reset() {
        cancel()
        plan = nil
        lastScroll = nil
        motion = (0, 0)
        latency = 0.05
    }

    func cancel() {
        wake?.finish()
        wake = nil
        owner = nil
        for read in reads.values { read.task?.cancel() }
        reads.removeAll()
    }

    @MainActor
    func update(_ window: DirectoryWindow, rows: Range<Int>, previous: Int, now: TimeInterval) -> Bool {
        // Relayout can repeat a row, including in the middle of a reversal.
        if lastScroll == nil || rows.lowerBound != previous {
            motion = (rows.lowerBound - previous, lastScroll.map { now - $0 } ?? 0)
            lastScroll = now
        }
        let next = window.plan(for: rows, movement: motion.delta, elapsed: motion.elapsed, latency: latency)
        #if os(macOS) && DEBUG
        ScrollFrameProbe.active?.work.viewport(missing: next.visible.filter { window.blocks[$0] == nil }, now: now)
        #endif
        guard plan != next else { return false }
        plan = next
        detach()
        for (start, read) in reads {
            if next.offsets.contains(start) {
                #if os(macOS) && DEBUG
                if read.result == nil { ScrollFrameProbe.active?.work.reuses += 1 }
                #endif
            } else {
                reads.removeValue(forKey: start)
                read.task?.cancel()
            }
        }
        return true
    }

    private func detach() {
        // Cancellation may have terminated the stream before its consumer
        // has resumed on the main actor. Never hand off those reads.
        if case .terminated = wake?.yield() {
            cancel()
        } else {
            wake?.finish()
            wake = nil
            owner = nil
        }
    }

    /// A new view task observes the same reads, including a response that
    /// arrived between tasks. Departing the view cancels the current owner.
    @MainActor
    func load(_ listing: DirectoryListing, using client: any DirectoryEventClient,
              installed: () -> Void) async throws {
        guard let plan, !Task.isCancelled else { return }
        let source = try DirectoryBlockSource(listing)
        let id = UUID()
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        detach()
        owner = id
        wake = signal
        defer { if owner == id { cancel() } }
        signal.yield()
        for await _ in events {
            guard owner == id, !Task.isCancelled else { return }
            // Process errors even on a retained neighbor. A version change
            // or revoked access invalidates the entire result.
            if let error = readFailure { throw error }
            for start in plan.offsets {
                if !plan.visible.contains(start), plan.visible.contains(where: { listing[$0] == nil }) { break }
                guard case .success(let items) = reads[start]?.result else { continue }
                reads.removeValue(forKey: start)
                #if os(macOS) && DEBUG
                let work = ScrollFrameProbe.active?.work
                let began = work.map { _ in ProcessInfo.processInfo.systemUptime }
                #endif
                try listing.install(items, at: start, keeping: plan.offsets)
                installed()
                #if os(macOS) && DEBUG
                if let work, let began {
                    let now = ProcessInfo.processInfo.systemUptime
                    work.installs += 1
                    work.installMS += (now - began) * 1000
                    work.filled(start, now: now)
                }
                #endif
            }

            let missing = plan.offsets.filter { listing[$0] == nil }
            guard !missing.isEmpty else { return }
            // Both slots can serve visible rows. Use only one for speculation
            // so a jump need not wait for a cancelled read to drain.
            let visible = missing.prefix { plan.visible.contains($0) }
            if visible.isEmpty, !reads.isEmpty { continue }
            let targets = visible.isEmpty ? missing.prefix(1) : visible
            for start in targets where reads[start] == nil && running < 2 {
                begin(start, source: source, client: client)
            }
        }
    }

    private var readFailure: Error? {
        var failure: Error?
        for read in reads.values {
            guard case .failure(let error) = read.result else { continue }
            let code = (error as? DirectoryFailure)?.code
            if code == .accessDenied { return error }
            if failure == nil || code == .staleResult { failure = error }
        }
        return failure
    }

    @MainActor
    private func begin(_ start: Int, source: DirectoryBlockSource, client: any DirectoryEventClient) {
        let read = Read()
        reads[start] = read
        running += 1
        read.task = Task { @MainActor in
            defer {
                running -= 1
                wake?.yield()
            }
            guard !Task.isCancelled else { return }
            let began = ProcessInfo.processInfo.systemUptime
            #if os(macOS) && DEBUG
            let work = ScrollFrameProbe.active?.work
            work?.beganReading(start)
            defer { work?.endedReading(start) }
            #endif
            do {
                let items = try await source.block(at: start, using: client)
                guard !Task.isCancelled else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                latency += (min(0.5, elapsed) - latency) * 0.25
                #if os(macOS) && DEBUG
                if work === ScrollFrameProbe.active?.work { work?.readMS += elapsed * 1000 }
                #endif
                read.result = .success(items)
            } catch {
                if !Task.isCancelled { read.result = .failure(error) }
            }
        }
    }
}
