import Foundation

/// One file store, task queue and metadata store per running Folio application.
/// Views keep independent navigation and selection, even when showing the same directory.
@MainActor
final class FolioContext {
    // The first window must not initialize the file store during layout.
    private(set) static var initializedShared: FolioContext?
    static let shared: FolioContext = {
        let context = FolioContext(dataDirectory: FolioConfiguration.dataDirectory,
                                   initialDirectory: FolioConfiguration.initialDirectory)
        initializedShared = context
        return context
    }()
    let dataDirectory: URL
    let initialLocation: FolioLocation
    let source: FolioSourceKey
    let instanceID: String
    let directories = DirectorySnapshots()
    var localReads = [ObjectIdentifier: LocalRead]()
    lazy var usbVolumes = USBVolumes()
    lazy var network = NetworkMounts(directory: dataDirectory, settings: .shared)
    lazy var operations = FileOperations(context: self)
    lazy var directoryHistory = DirectoryHistory(folder: dataDirectory, source: source)
    lazy var information = FileInformation(context: self)
    lazy var recentFiles = RecentFiles.live()

    init(dataDirectory: URL, initialDirectory: URL = .homeDirectory) {
        self.dataDirectory = dataDirectory
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let marker = dataDirectory.appending(path: "library-id")
        let previous = try? String(contentsOf: marker, encoding: .utf8)
        let id: String
        if let previous, previous.utf8.count == 32, previous.allSatisfy(\.isHexDigit) {
            id = previous
        } else {
            id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            try? Data(id.utf8).write(to: marker, options: .withoutOverwriting)
        }
        self.instanceID = id
        let source = FolioSourceKey(instanceID: id, sourceID: "local")
        self.source = source
        initialLocation = .with {
            $0.source = source
            $0.address.local.kind = .directory
            $0.address.local.path = LocalFiles.path(of: initialDirectory)
        }
    }

    #if DEBUG
    func waitForDirectoryReads() async throws {
        guard FolioConfiguration.isTesting else { return }
        let marker = dataDirectory.appending(path: "pause-directory-reads")
        while FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    #endif

    func page(_ query: DirectoryPageQuery, observingChanges: Bool = false) async throws -> FolioDirectoryPage {
        #if DEBUG
        try await waitForDirectoryReads()
        #endif
        try query.validate()
        guard query.location.source == source else { throw DirectoryFailure(.accessDenied) }
        if case .archiveMember = query.location.address.value {
            return try await operations.archivePage(query)
        }
        return try await directories.page(query, observing: observingChanges ? information : nil)
    }

    func resolve(_ selection: FolioResultSelection) async throws -> [FolioActionSource] {
        guard selection.directoryID.source == source else { throw DirectoryFailure(.accessDenied) }
        return try await directories.resolve(selection)
    }
}
