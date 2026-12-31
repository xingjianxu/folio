import Darwin
import Foundation
import Testing
@testable import Folio

final class CommandLineInstallerTests {
    private let home = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    private let script = Data("#!/bin/bash\necho folio\n".utf8)
    private var command: URL { home.appending(path: ".local/bin/folio") }
    private let files = FileManager.default

    init() throws {
        try files.createDirectory(at: home, withIntermediateDirectories: false)
    }

    deinit { try? files.removeItem(at: home) }

    private func launch(_ version: String = "1.0 (1)", script: Data? = nil, path: [String] = []) throws {
        try CommandLineInstaller.installIfNeeded(script: script ?? self.script, version: version,
                                                 home: home, searchDirectories: path)
    }

    @Test func installsOnceAndRestoresMissingCommand() throws {
        try launch()
        #expect(try Data(contentsOf: command) == script)
        #expect(files.isExecutableFile(atPath: command.path))
        let installed = try LocalFiles.version(at: command)
        try launch()
        #expect(try LocalFiles.version(at: command) == installed)
        try files.removeItem(at: command)
        try launch()
        #expect(try Data(contentsOf: command) == script)
        #expect(files.isExecutableFile(atPath: command.path))
    }

    @Test func updatesForBuildOrScriptChangesAndRestoresExecutePermission() throws {
        try launch()
        let first = try LocalFiles.version(at: command)
        try launch("1.0 (2)")
        #expect(try LocalFiles.version(at: command) != first)
        let updated = script + Data("# new\n".utf8)
        try launch("1.0 (2)", script: updated)
        #expect(try Data(contentsOf: command) == updated)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: command.path)
        try launch("1.0 (2)", script: updated)
        #expect(files.isExecutableFile(atPath: command.path))
        #expect(try files.contentsOfDirectory(atPath: command.deletingLastPathComponent().path) == ["folio"])
    }

    @Test func upgradesOriginalUnmarkedCopy() throws {
        let original = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "CommandLineFixtures/folio-107.sh")
        try files.createDirectory(at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: original).write(to: command)
        try launch()
        #expect(try Data(contentsOf: command) == script)
        #expect(files.isExecutableFile(atPath: command.path))
    }

    @Test func preservesUnrelatedAndEditedCommands() throws {
        try files.createDirectory(at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
        let other = Data(repeating: 65, count: 1060)
        try other.write(to: command)
        try launch()
        #expect(try Data(contentsOf: command) == other)
        try files.removeItem(at: command)
        try launch()
        // In-place edits can leave the old extended attribute intact.
        let file = try FileHandle(forWritingTo: command)
        let changed = Data(repeating: 65, count: script.count)
        try file.write(contentsOf: changed)
        try file.close()
        let edited = try LocalFiles.version(at: command)
        try launch("2.0 (3)")
        #expect(try LocalFiles.version(at: command) == edited)
        #expect(try Data(contentsOf: command) == changed)
    }

    @Test func preservesLinksAndDirectories() throws {
        try launch()
        let other = home.appending(component: "other")
        try files.linkItem(at: command, to: other)
        try launch("2", script: Data("new".utf8))
        #expect(try LocalFiles.metadata(command).st_nlink == 2)
        try files.removeItem(at: command)
        try files.createSymbolicLink(at: command, withDestinationURL: other)
        try launch("2", script: Data("new".utf8))
        #expect(try files.destinationOfSymbolicLink(atPath: command.path) == other.path)
        #expect(try Data(contentsOf: other) == script)
        try files.removeItem(at: other)
        try launch()
        #expect(try files.destinationOfSymbolicLink(atPath: command.path) == other.path)
        try files.removeItem(at: command)
        try files.createDirectory(at: command, withIntermediateDirectories: false)
        try launch()
        #expect(try files.contentsOfDirectory(atPath: command.path).isEmpty)
    }

    @Test func doesNotFollowRedirectedInstallDirectories() throws {
        let other = home.appending(component: "other")
        try files.createDirectory(at: other, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: home.appending(component: ".local"), withDestinationURL: other)
        try launch()
        #expect(try files.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    @Test func avoidsShadowingCommandsInSearchPath() throws {
        let other = home.appending(component: "folio")
        try Data("other".utf8).write(to: other)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: other.path)
        try launch(path: [command.deletingLastPathComponent().path, home.path])
        #expect(!files.fileExists(atPath: command.path))
        #expect(try Data(contentsOf: other) == Data("other".utf8))
    }

    @Test func retriesAfterInstallationFailure() throws {
        try files.removeItem(at: home)
        #expect(throws: (any Error).self) { try launch() }
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        try launch()
        #expect(try Data(contentsOf: command) == script)
    }
}
