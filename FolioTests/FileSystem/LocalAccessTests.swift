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
