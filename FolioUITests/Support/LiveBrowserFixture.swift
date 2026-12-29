import XCTest

/// Every launched app uses a private file tree and a fresh data directory.
@MainActor
final class LiveBrowserFixture {
    let root = URL.temporaryDirectory.appending(path: "f\(UUID().uuidString.prefix(8))")
    var directory: URL { root.appending(path: "Fixture") }
    var data: URL { root.appending(path: "data") }

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    func start(withTrashFixture: Bool = false, initialDirectory: URL? = nil) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let initialDirectory {
            try initialDirectory.path.write(to: root.appending(path: "starting-path"), atomically: true, encoding: .utf8)
        }
        if withTrashFixture {
            for volume in ["Studio", "Archive"] {
                try manager.createDirectory(at: data.appending(path: volume), withIntermediateDirectories: true)
            }
        }
    }

    func launch(arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"] + arguments
        app.launchEnvironment["FOLIO_TEST_DATA_DIR"] = data.path
        if FileManager.default.fileExists(atPath: data.appending(path: "Studio").path) {
            app.launchEnvironment["FOLIO_TEST_TRASH_DATA_DIR"] = data.path
        }
        app.launch()
        return app
    }

    func thumbnailEntries() throws -> Set<URL> {
        Set(try FileManager.default.contentsOfDirectory(
            at: data.appending(path: "thumbnails-v1"), includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ))
    }

    // A single image has separate cache entries at list and preview
    // resolutions. Wait for exactly one additional entry, retaining the first.
    func waitForThumbnail(after previous: Set<URL> = []) throws -> URL {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let entries = try? thumbnailEntries(), entries.count == previous.count + 1,
               previous.isSubset(of: entries), let added = entries.subtracting(previous).first {
                return added
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw NSError(domain: "LiveBrowserFixture", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "等待第 \(previous.count + 1) 份缩略图超时，当前有 \(try thumbnailEntries().count) 份。"
        ])
    }

    func withDirectoryReadsPaused(_ body: () -> Void) throws {
        let marker = data.appending(path: "pause-directory-reads")
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        body()
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}
