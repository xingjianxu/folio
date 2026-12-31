import Foundation

enum FolioConfiguration {
    static var downloadsDirectory: URL {
        #if DEBUG
        if isTesting { return dataDirectory.appending(component: "Downloads", directoryHint: .isDirectory) }
        #endif
        return .downloadsDirectory
    }

    static var dataDirectory: URL {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["FOLIO_TEST_DATA_DIR"] {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        if usesSamples { return testDirectory }
        return URL.applicationSupportDirectory.appending(path: "FolioNative-Debug", directoryHint: .isDirectory)
        #else
        return URL.applicationSupportDirectory.appending(path: "FolioNative", directoryHint: .isDirectory)
        #endif
    }

    #if DEBUG
    private static let testDirectory = URL.temporaryDirectory.appending(path: "FolioTests-\(UUID())")
    #endif

    static var defaults: UserDefaults? {
        if isTesting { return nil }
        return UserDefaults(suiteName: (Bundle.main.bundleIdentifier ?? "cn.bixlab.Folio") + ".Native")
    }

    static var initialDirectory: URL {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["FOLIO_TEST_DATA_DIR"] {
            let root = URL(filePath: path).deletingLastPathComponent()
            if let path = try? String(contentsOf: root.appending(path: "starting-path"), encoding: .utf8) {
                return URL(filePath: path, directoryHint: .isDirectory)
            }
            return root.appending(path: "Fixture", directoryHint: .isDirectory)
        }
        #endif
        return .homeDirectory
    }

    static var usesSamples: Bool {
        #if DEBUG
        let process = ProcessInfo.processInfo
        if process.environment["FOLIO_TEST_DATA_DIR"] != nil { return false }
        return process.arguments.contains("--test-sample-browser")
            || process.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            || process.environment["XCTestConfigurationFilePath"] != nil
        #else
        return false
        #endif
    }

    static var isTesting: Bool {
        #if DEBUG
        usesSamples || ProcessInfo.processInfo.environment["FOLIO_TEST_DATA_DIR"] != nil
        #else
        false
        #endif
    }
}
