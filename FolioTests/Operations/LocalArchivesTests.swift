import Foundation
import Testing
@testable import Folio

@Suite(.timeLimit(.minutes(1)))
struct LocalArchivesTests {
    private func makeRoot() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "la-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    private func makeSourceKey() -> FolioSourceKey {
        FolioSourceKey(instanceID: UUID().uuidString)
    }

    @Test func multiFileExtractionCompletesWithoutStagingLeftoversAndMatchesContents() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let payloadDir = root.appending(path: "bundle")
        try files.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        var expected: [String: Data] = [:]
        for index in 0..<220 {
            let sub = payloadDir.appending(path: "dir-\(index % 10)")
            try files.createDirectory(at: sub, withIntermediateDirectories: true)
            let name = "file-\(index).txt"
            let content = Data("archive-member-\(index)-payload".utf8)
            try content.write(to: sub.appending(path: name))
            expected["dir-\(index % 10)/\(name)"] = content
        }

        let archiveURL = root.appending(path: "bundle.zip")
        var options = FolioArchiveOptions()
        options.format = .zip
        let writer = try ArchiveWriter(archiveURL, options: options, password: "")
        try writer.append(payloadDir, path: "bundle")
        try writer.closeAndVerify(archiveURL, password: "")
        try writer.closeStaging()

        let source = makeSourceKey()
        let archives = LocalArchives(source: source)
        let resource = try LocalFiles.resource(at: archiveURL, source: source)
        let inspection = try await archives.inspect(resource, preview: false, password: "")
        let destination = root.appending(path: "extracted")
        try await archives.extract(inspection.member.archiveSource, to: destination, password: "")

        for (relPath, data) in expected {
            #expect(try Data(contentsOf: destination.appending(path: "bundle/" + relPath)) == data)
        }
        let leftovers = try files.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".folio-") }
        #expect(leftovers.isEmpty)
    }

    @Test func concurrentArchiveBrowseDoesNotBlockDuringCreationOrExtraction() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default

        // Build a small browsable archive.
        let smallDir = root.appending(path: "small")
        try files.createDirectory(at: smallDir, withIntermediateDirectories: true)
        try Data("hello-browse".utf8).write(to: smallDir.appending(path: "note.txt"))
        let smallZip = root.appending(path: "small.zip")
        var smallOpts = FolioArchiveOptions()
        smallOpts.format = .zip
        let smallWriter = try ArchiveWriter(smallZip, options: smallOpts, password: "")
        try smallWriter.append(smallDir.appending(path: "note.txt"), path: "note.txt")
        try smallWriter.closeAndVerify(smallZip, password: "")
        try smallWriter.closeStaging()

        // Create pseudo-random incompressible input so 7-Zip compression takes noticeable CPU time.
        let heavyDir = root.appending(path: "heavy")
        try files.createDirectory(at: heavyDir, withIntermediateDirectories: true)
        var rng = SystemRandomNumberGenerator()
        var randomBytes = [UInt8](repeating: 0, count: 8 * 1024 * 1024)
        for idx in stride(from: 0, to: randomBytes.count, by: 8) {
            let value = rng.next()
            withUnsafeBytes(of: value) { raw in
                for j in 0..<8 where idx + j < randomBytes.count {
                    randomBytes[idx + j] = raw[j]
                }
            }
        }
        let heavyFile = heavyDir.appending(path: "noise.bin")
        try Data(randomBytes).write(to: heavyFile)

        let source = makeSourceKey()
        let archives = LocalArchives(source: source)
        let smallRes = try LocalFiles.resource(at: smallZip, source: source)
        let heavyRes = try LocalFiles.resource(at: heavyFile, source: source)
        let heavyOut = root.appending(path: "heavy.7z")

        var createPlan = FileActionPlan()
        createPlan.instanceID = source.instanceID
        createPlan.requestID = UUID().uuidString
        createPlan.kind = .createArchive
        createPlan.sources = [heavyRes.archiveSource]
        createPlan.archiveOptions.format = .seven
        createPlan.archiveOptions.level = 7

        let writeTask = Task {
            try await archives.perform(createPlan, index: 0, target: heavyOut, password: "")
        }
        // Give archiveWrite worker a moment to enter 7-Zip compression.
        try await Task.sleep(for: .milliseconds(30))

        let browseStart = ProcessInfo.processInfo.systemUptime
        let inspected = try await archives.inspect(smallRes, preview: false, password: "")
        var query = DirectoryPageQuery()
        query.location.source = source
        query.location.address = inspected.member.address
        query.window.limit = 16
        let page = try await archives.page(query)
        let browseElapsed = ProcessInfo.processInfo.systemUptime - browseStart

        #expect(page.entries.map(\.resource.displayName) == ["note.txt"])
        #expect(browseElapsed < 0.5, "browsing waited \(browseElapsed)s behind compression")
        _ = try await writeTask.value
        #expect(files.fileExists(atPath: heavyOut.path))
    }

    @Test func cancellingArchiveCreationOrExtractionAbortsPromptlyAndCleansStaging() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default

        let heavyDir = root.appending(path: "cancel-heavy")
        try files.createDirectory(at: heavyDir, withIntermediateDirectories: true)
        var rng = SystemRandomNumberGenerator()
        var randomBytes = [UInt8](repeating: 0, count: 16 * 1024 * 1024)
        for idx in stride(from: 0, to: randomBytes.count, by: 8) {
            let value = rng.next()
            withUnsafeBytes(of: value) { raw in
                for j in 0..<8 where idx + j < randomBytes.count {
                    randomBytes[idx + j] = raw[j]
                }
            }
        }
        let heavyFile = heavyDir.appending(path: "blob.bin")
        try Data(randomBytes).write(to: heavyFile)

        let source = makeSourceKey()
        let archives = LocalArchives(source: source)
        let heavyRes = try LocalFiles.resource(at: heavyFile, source: source)
        let heavyOut = root.appending(path: "cancelled.7z")

        var plan = FileActionPlan()
        plan.instanceID = source.instanceID
        plan.requestID = UUID().uuidString
        plan.kind = .createArchive
        plan.sources = [heavyRes.archiveSource]
        plan.archiveOptions.format = .seven
        plan.archiveOptions.level = 9

        let task = Task {
            try await archives.perform(plan, index: 0, target: heavyOut, password: "")
        }
        try await Task.sleep(for: .milliseconds(80))
        let cancelAt = ProcessInfo.processInfo.systemUptime
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        let unwindElapsed = ProcessInfo.processInfo.systemUptime - cancelAt
        #expect(unwindElapsed < 2.0)
        #expect(!files.fileExists(atPath: heavyOut.path))
        let leftovers = try files.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".folio-") }
        #expect(leftovers.isEmpty)
    }
}
