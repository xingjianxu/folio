#if os(macOS)
import Foundation
import Security
import Testing
@testable import Folio

@MainActor
struct LocalAccessTests {
    @Test func appRunsOutsideSandbox() throws {
        let task = try #require(SecTaskCreateFromSelf(nil))
        let entitlement = SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
        #expect(entitlement as? Bool != true)
    }

    @Test func directorySnapshotPreservesMetadataAndPermissions() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "Read Only")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? files.removeItem(at: root)
        }
        let regular = folder.appending(path: "Readable")
        let denied = folder.appending(path: "Denied")
        try Data("visible".utf8).write(to: regular)
        try Data("protected".utf8).write(to: denied)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: denied.path)
        try files.linkItem(at: regular, to: folder.appending(path: "Hard Link"))
        try files.createSymbolicLink(atPath: folder.appending(path: "Broken Link").path, withDestinationPath: "missing")
        try files.createDirectory(at: folder.appending(path: "Examples.localized"), withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "._sidecar"))
        try Data().write(to: folder.appending(path: "._\u{0301}sidecar"))
        try files.createDirectory(at: folder.appending(path: "._Directory"), withIntermediateDirectories: false)
        try files.createSymbolicLink(atPath: folder.appending(path: "._Link").path, withDestinationPath: "Readable")
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let context = FolioContext(dataDirectory: root.appending(path: "Library"), initialDirectory: folder)
        let query = DirectoryQuery(location: nil, ascending: true, text: "", locate: false)
        let page = try await context.page(query.request(at: context.initialLocation, offset: 0, limit: 128))
        #expect(page.failures.isEmpty)
        let baseline = try LocalFiles.children(of: folder).map { try LocalFiles.resource(at: $0, source: context.source) }
        let resources = Dictionary(uniqueKeysWithValues: page.entries.map { ($0.resource.fileName, $0.resource) })
        #expect(resources.count == 7)
        for original in baseline {
            let resource = try #require(resources[original.fileName])
            #expect(resource == original)
            #expect(resource.accessedUnixMillis == original.accessedUnixMillis)
            #expect(!resource.capabilities.delete)
        }
        #expect(resources["Denied"]?.capabilities.read == false)
        #expect(resources["Broken Link"]?.capabilities.read == true)
    }

    @Test func deniedDirectoryCanBeRetriedAfterAccessIsRestored() throws {
        let files = FileManager.default
        let parent = files.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = parent.appending(path: "data")
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            try? files.removeItem(at: parent)
        }
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent.path)
        do {
            _ = try LocalFiles.metadata(directory)
            Issue.record("Read an inaccessible directory")
        } catch let failure as DirectoryFailure {
            #expect(failure.code == .accessDenied)
            #expect(failure.message.contains("无权访问"))
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        #expect(try LocalFiles.metadata(directory).st_ino != 0)
    }
}
#endif
