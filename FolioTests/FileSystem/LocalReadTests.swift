#if os(macOS)
import Foundation
import Testing
@testable import Folio

@MainActor
struct LocalReadTests {
    private let offset: UInt64 = (1 << 33) + 193

    @Test(arguments: [false, true])
    func readSparseFileAtUnalignedOffsets(immutable: Bool) async throws {
        try await withFile { context, id, file in
            let files = FileManager.default
            if immutable { try files.setAttributes([.immutable: true], ofItemAtPath: file.path) }
            defer { if immutable { try? files.setAttributes([.immutable: false], ofItemAtPath: file.path) } }
            let original = try FileHandle(forReadingFrom: file)
            defer { try? original.close() }
            let expired = try await context.withLocalRead(for: id) { read in
                #expect(read.size == offset + 131072)
                for position in [offset + 65122, 0, offset - 51, offset + 7, offset / 2] {
                    try original.seek(toOffset: position)
                    let expected = try #require(try original.read(upToCount: 65536))
                    #expect(try await read.read(offset: position, count: 65536) == expected)
                }
                #expect(try await read.read(offset: read.size, count: 0).isEmpty)
                await #expect(throws: POSIXError(.EINVAL)) { try await read.read(offset: .max, count: 2) }
                return read
            }
            await #expect(throws: POSIXError(.EBADF)) { try await expired.read(offset: 0, count: 1) }
        }
    }

    @Test(arguments: [false, true])
    func rejectsForeignIdentityAndInvalidatesAfterChange(truncate: Bool) async throws {
        try await withFile { context, id, file in
            var foreign = id
            foreign.source.instanceID = "other"
            do {
                _ = try await context.withLocalRead(for: foreign) { _ in Issue.record("Foreign file opened") }
            } catch let error as DirectoryFailure {
                #expect(error.code == .accessDenied)
            }
            try await context.withLocalRead(for: id) { read in
                let writer = try FileHandle(forWritingTo: file)
                defer { try? writer.close() }
                if truncate {
                    try writer.truncate(atOffset: 0)
                } else {
                    try writer.write(contentsOf: Data("other".utf8))
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                                          ofItemAtPath: file.path)
                }
                await #expect(throws: POSIXError(.ESTALE)) { try await read.read(offset: 0, count: 1) }
                await #expect(throws: POSIXError(.EBADF)) { try await read.read(offset: 0, count: 1) }
            }
        }
    }

    @Test func openReadFollowsRenameWhileStaticVersionIsInvalidated() async throws {
        try await withFile { context, id, file in
            try await context.withLocalRead(for: id) { read in
                let renamed = file.appendingPathExtension("moved")
                try FileManager.default.moveItem(at: file, to: renamed)
                #expect(try await read.read(offset: 0, count: 5) == Data("first".utf8))
                await #expect(throws: POSIXError(.ESTALE)) {
                    try await read.read(offset: 0, count: 0, requireSameVersion: true)
                }
            }
        }
    }

    @Test func concurrentReadsAndClosePreserveDescriptorLifetime() async throws {
        try await withFile { _, id, file in
            let read = try LocalRead.open(url: file, id: id)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<16 {
                    group.addTask {
                        let bytes = try await read.read(offset: 0, count: 5)
                        #expect(bytes == Data("first".utf8))
                    }
                }
                try await group.waitForAll()
            }
            let offset = offset
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<16 {
                    group.addTask {
                        do {
                            let bytes = try await read.read(offset: offset, count: 131072)
                            #expect(bytes.count == 131072)
                            #expect(bytes.prefix(4) == Data([0, 1, 2, 3]))
                        } catch let error as POSIXError {
                            #expect(error.code == .EBADF)
                        }
                    }
                }
                group.addTask { read.close() }
                try await group.waitForAll()
            }
            await #expect(throws: POSIXError(.EBADF)) { try await read.read(offset: 0, count: 1) }

            let replaced = try LocalRead.open(url: file, id: id)
            try Data("replacement".utf8).write(to: file, options: .atomic)
            await #expect(throws: POSIXError(.ESTALE)) { try await replaced.read(offset: 0, count: 1) }
        }
    }

    @Test func cancellationInvalidatesActiveRead() async throws {
        try await withFile { context, id, _ in
            let (opened, signal) = AsyncStream<LocalRead>.makeStream()
            let preview = Task {
                defer { signal.finish() }
                try await context.withLocalRead(for: id) { read in
                    signal.yield(read)
                    try await Task.sleep(for: .seconds(20))
                }
            }
            var iterator = opened.makeAsyncIterator()
            let cancelled = try #require(await iterator.next())
            preview.cancel()
            await #expect(throws: CancellationError.self) { try await preview.value }
            await #expect(throws: POSIXError(.EBADF)) { try await cancelled.read(offset: 0, count: 1) }
        }
    }

    private func withFile(
        _ check: (FolioContext, FolioResourceID, URL) async throws -> Void
    ) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "r\(UUID().uuidString.prefix(8))")
        let initial = root.appending(path: "fixture")
        let data = root.appending(path: "data")
        try files.createDirectory(at: initial, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let file = initial.appending(path: "large")
        try Data("first".utf8).write(to: file)
        let writer = try FileHandle(forWritingTo: file)
        try writer.seek(toOffset: offset)
        try writer.write(contentsOf: Data((0..<131072).map { UInt8(truncatingIfNeeded: $0) }))
        try writer.close()
        let context = FolioContext(dataDirectory: data, initialDirectory: initial)
        let browser = BrowserState(client: LocalDirectorySource(context: context))
        await browser.loadPending()
        let resource = try #require(browser.directory?.items.first?.resource)
        try await check(context, resource.id, file)
        #expect(context.localReads.isEmpty)
    }
}
#endif
