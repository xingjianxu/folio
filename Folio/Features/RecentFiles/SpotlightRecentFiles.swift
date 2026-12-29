import Foundation

struct RecentFile: Codable, Equatable, Sendable {
    let url: URL
    let opened: Date
}

// Confine NSMetadataQuery, its observers and all result reads to one serial
// operation queue. Only immutable URLs and dates cross into the application.
final class SpotlightRecentFiles: @unchecked Sendable {
    typealias Results = AsyncThrowingStream<[RecentFile], Error>
    private let queue = OperationQueue()
    private let query = NSMetadataQuery()
    private var observers: [NSObjectProtocol] = []

    init() {
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
    }

    func results(scopes: [String] = [NSMetadataQueryIndexedLocalComputerScope]) -> Results {
        Results(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuation.onTermination = { [self] _ in
                queue.addOperation { [self] in
                    observers.forEach(NotificationCenter.default.removeObserver)
                    observers.removeAll()
                    query.stop()
                }
            }
            queue.addOperation { [self] in
                query.operationQueue = queue
                query.searchScopes = scopes
                query.predicate = NSPredicate(format: "kMDItemLastUsedDate > %@ AND NOT (kMDItemContentTypeTree == 'public.folder')",
                                               Date(timeIntervalSince1970: 0) as NSDate)
                for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
                    observers.append(NotificationCenter.default.addObserver(
                        forName: name, object: query, queue: nil
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.query.disableUpdates()
                        defer { self.query.enableUpdates() }
                        var files: [RecentFile] = []
                        for i in 0..<self.query.resultCount {
                            guard let item = self.query.result(at: i) as? NSMetadataItem,
                                  let date = item.value(forAttribute: "kMDItemLastUsedDate") as? Date,
                                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
                            files.append(RecentFile(url: URL(filePath: path, directoryHint: .notDirectory), opened: date))
                        }
                        continuation.yield(files)
                    })
                }
                if !query.start() {
                    continuation.finish(throwing: DirectoryFailure("无法启动 Spotlight 查询。"))
                }
            }
        }
    }
}
