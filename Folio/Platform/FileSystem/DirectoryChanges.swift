import CoreServices
import Foundation

/// A watcher is owned only by its observing task. Bursts are coalesced because
/// each delivery requests a fresh snapshot rather than replaying individual paths.
@MainActor
final class DirectoryChanges {
    private final class Sink: Sendable {
        let updates: AsyncStream<DirectoryChange>.Continuation
        let recursive: Bool
        let root: String
        let prefix: String

        init(_ updates: AsyncStream<DirectoryChange>.Continuation, url: URL, recursive: Bool) {
            self.updates = updates
            self.recursive = recursive
            root = url.resolvingSymlinksInPath().path
            prefix = root == "/" ? root : root + "/"
        }

        func affectsListing(_ path: String) -> Bool {
            // FSEvents is recursive. Ignore writes in descendants, especially
            // Folio's own database and thumbnail cache while browsing Home.
            if recursive { return true }
            guard path != root else { return true }
            guard path.hasPrefix(prefix) else { return true }
            return !path.dropFirst(prefix.count).contains("/")
        }
    }

    // FSEvents retains its callback context until invalidation. Keep the callback
    // nonisolated so it can filter bursts without entering the main actor.
    private nonisolated static let receive: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info else { return }
        let sink = Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue()
        let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        var changed = false
        for index in 0..<count where flags[index] & UInt32(kFSEventStreamEventFlagHistoryDone) == 0 {
            if flags[index] & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 {
                sink.updates.yield(.reload)
                return
            }
            if sink.affectsListing(String(cString: names[index])) { changed = true }
        }
        if changed { sink.updates.yield(.contents) }
    }
    private static let queue = DispatchQueue(label: "folio.fsevents", qos: .utility)

    let stream: AsyncStream<DirectoryChange>
    private let events: FSEventStreamRef
    private let sink: Sink

    init(url: URL, after eventID: UInt64, recursive: Bool = false) throws {
        let (stream, continuation) = AsyncStream<DirectoryChange>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.stream = stream
        let sink = Sink(continuation, url: url, recursive: recursive)
        self.sink = sink
        var context = Self.context(for: sink)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        guard let events = FSEventStreamCreate(nil, Self.receive, &context, [sink.root] as CFArray,
                                               eventID, 0.12, UInt32(flags)) else { throw DirectoryFailure(.io) }
        self.events = events
        FSEventStreamSetDispatchQueue(events, Self.queue)
        guard FSEventStreamStart(events) else {
            FSEventStreamInvalidate(events)
            FSEventStreamRelease(events)
            throw DirectoryFailure(.io)
        }
    }

    private nonisolated static func context(for sink: Sink) -> FSEventStreamContext {
        FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                return UnsafeRawPointer(Unmanaged<Sink>.fromOpaque(pointer).retain().toOpaque())
            },
            release: { pointer in
                if let pointer { Unmanaged<Sink>.fromOpaque(pointer).release() }
            }, copyDescription: nil
        )
    }

    func close() {
        FSEventStreamStop(events)
        FSEventStreamInvalidate(events)
        FSEventStreamRelease(events)
        sink.updates.finish()
    }
}
