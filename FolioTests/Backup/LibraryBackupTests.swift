import CryptoKit
import Foundation
import Testing
@testable import Folio

@MainActor
struct LibraryBackupTests {
    @Test func exportsSelectedMetadataWithDigestAndRejectsStalePreviews() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = FolioContext(dataDirectory: folder)
        let information = context.information
        try await information.change { @Sendable state in
            for i in 1...128 { state.tags[Catalog.id()] = "\(i)" + String(repeating: "图", count: 200) }
        }
        let service = LibraryBackup(context: context)
        let file = folder.appending(path: "backup.ndjson")
        try Data("replace".utf8).write(to: file)
        try await service.export([.tags], to: file)
        let data = try Data(contentsOf: file)
        #expect(data.count > 65_536)
        let lines = data.split(separator: 10)
        #expect(lines.count == 130)
        let trailer = try #require(lines.last)
        let footer = try #require(JSONSerialization.jsonObject(with: trailer) as? [String: Any])
        let hash = SHA256.hash(data: data.dropLast(trailer.count + 1)).map { String(format: "%02x", $0) }.joined()
        #expect(footer["sha256"] as? String == hash)
        let archive = try LibraryBackupArchive(copying: file)
        #expect(archive.manifest.instanceID == context.instanceID)
        #expect(archive.manifest.categories == [.tags])
        try data.dropLast().write(to: file, options: .atomic)
        let truncated = try LibraryBackupArchive(copying: file)
        await #expect(throws: LibraryBackupFailure.self) { try await service.preview(truncated, categories: [.tags]) }
        try await information.change { @Sendable state in state.tags.removeAll() }
        let preview = try await service.preview(archive, categories: [.tags])
        #expect(!preview.applied)
        #expect(preview.categories.first?.inserted == 128)
        #expect(await information.catalog.tags.isEmpty)
        let applied = try await service.confirm(archive, categories: [.tags], preview: preview)
        #expect(applied.applied)
        #expect(applied.categories == preview.categories)
        #expect(await information.catalog.tags.count == 128)
        await #expect(throws: LibraryBackupFailure.self) {
            try await service.confirm(archive, categories: [.tags], preview: preview)
        }
    }

    @Test func externalRenameKeepsMetadataAndRestoringOtherLibraryRequiresRelink() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = folder.appending(path: "before.md")
        let after = folder.appending(path: "after.md")
        try Data("hello".utf8).write(to: before)
        let directory = folder.appending(path: "A")
        let context = FolioContext(dataDirectory: directory)
        let file = try LocalFiles.resource(at: before, source: context.source)
        let id = try await context.information.change { @Sendable state in
            let id = state.identify(file)
            state.tags["first"] = "First"
            state.files[id]?.tags.insert("first")
            return id
        }
        try FileManager.default.moveItem(at: before, to: after)
        await context.information.observeDirectory(folder)
        let saved = await context.information.catalog.files[id]
        #expect(saved?.resource.displayName == "after.md")
        #expect(saved?.tags == ["first"])
        let second = FolioContext(dataDirectory: directory)
        let pending = try await second.information.pendingFiles(id: id, after: nil)
        #expect(pending.records.isEmpty)
        #expect(await second.information.catalog.files[id] == saved)

        let backup = folder.appending(path: "archive.ndjson")
        try await LibraryBackup(context: context).export([.identities, .tags], to: backup)
        let different = FolioContext(dataDirectory: folder.appending(path: "B"))
        let receiver = LibraryBackup(context: different)
        let archive = try LibraryBackupArchive(copying: backup)
        let preview = try await receiver.preview(archive, categories: [.identities, .tags])
        #expect(preview.issues.first?.kind == .pendingIdentity)
        _ = try await receiver.confirm(archive, categories: [.identities, .tags], preview: preview)
        let client = InspectorRelinkClient(context: different, source: different.source)
        let record = try #require(try await client.list(folioID: id).records.first)
        let location = try client.location(for: after, kind: .file)
        let candidate = try await client.inspect(location, for: record, fingerprint: true)
        _ = try await client.confirm(candidate, for: record)
        #expect(try await client.list(folioID: id).records.isEmpty)
        #expect(await different.information.catalog.files[id]?.tags == ["first"])
    }
}

extension LibraryBackupTests {
    @Test func restoreSkipsExcludedMembersAndMissingRelationTargets() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = FolioContext(dataDirectory: folder.appending(path: "data"))
        let instance = context.instanceID
        let file = folder.appending(path: "review.txt")
        try Data().write(to: file)
        let reference = try LocalFiles.resource(at: file, source: context.source)
        let project = Catalog.id()
        let unknown = Catalog.id()
        let id = try await context.information.change { @Sendable state in
            let key = state.identify(reference)
            let scope = AttributeScope.collectionMember(collectionID: project)
            let record = FolioCollectionRecord.with { $0.id = project; $0.name = "Review" }
            state.albums = [Album(record: record, excluded: [key])]
            state.definitions.append(.init(id: Catalog.id(), instanceID: instance, scope: scope,
                                           fieldKey: "stage", label: "阶段", valueType: .text))
            state.definitions.append(.init(id: Catalog.id(), instanceID: instance, fieldKey: "related",
                                           label: "相关文件", valueType: .relation))
            state.files[key]?.fields = [
                .init(scope: scope, fieldKey: "stage", version: 1, value: .text("A"), updatedAt: .now),
                .init(scope: .global, fieldKey: "related", version: 1, value: .relation(.init(kind: .file, id: unknown)), updatedAt: .now)
            ]
            return key
        }
        let fileURL = folder.appending(path: "attributes.ndjson")
        let service = LibraryBackup(context: context)
        try await service.export([.attributes], to: fileURL)
        try await context.information.change { @Sendable state in state.files[id]?.fields = [] }
        let archive = try LibraryBackupArchive(copying: fileURL)
        let preview = try await service.preview(archive, categories: [.attributes])
        #expect(preview.issues.first?.kind == .missingReference)
        _ = try await service.confirm(archive, categories: [.attributes], preview: preview)
        #expect(await context.information.catalog.files[id]?.fields.isEmpty == true)
    }

    @Test func rejectsMalformedManifestBeforeCopyingOrCreatingStagingDirectory() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "backup-bad-\(UUID().uuidString.prefix(8))")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }

        func restoreTempDirs() -> Set<String> {
            let names = (try? files.contentsOfDirectory(atPath: files.temporaryDirectory.path)) ?? []
            return Set(names.filter { $0.hasPrefix("folio-restore-") })
        }

        let before = restoreTempDirs()
        let cases = [
            "not json\n",
            #"{"record":"manifest","format":"other","version":1,"instance_id":"x","created_ms":1,"categories":["tags"]}"# + "\n",
            #"{"record":"manifest","format":"folio-native-library","version":2,"instance_id":"x","created_ms":1,"categories":["tags"]}"# + "\n",
            #"{"record":"manifest","format":"folio-native-library","version":1,"instance_id":"x","created_ms":1,"categories":[]}"# + "\n",
            #"{"record":"manifest","format":"folio-native-library","version":1,"instance_id":"x","created_ms":1,"categories":["tags","tags"]}"# + "\n"
        ]
        let file = folder.appending(path: "bad.ndjson")
        for (index, header) in cases.enumerated() {
            let payload = Data(header.utf8) + Data(repeating: 0x20, count: 65_536)
            try payload.write(to: file, options: .atomic)
            #expect(throws: LibraryBackupFailure.self, "case \(index) should fail") {
                _ = try LibraryBackupArchive(copying: file)
            }
            #expect(restoreTempDirs() == before)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func reusesVerifiedPayloadAndRestoresLargeLibraryWithoutQuadraticSlowdown() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "backup-large-\(UUID().uuidString.prefix(8))")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let context = FolioContext(dataDirectory: folder.appending(path: "data"))
        let info = context.information
        let instance = context.instanceID
        let tagIDs = (0..<50).map { "tag\($0)" }
        let fileCount = 2_000
        let sampleURL = folder.appending(path: "sample.txt")
        try Data("ok".utf8).write(to: sampleURL)
        let sampleResource = try LocalFiles.resource(at: sampleURL, source: context.source)

        try await info.change { @Sendable state in
            for (index, tagID) in tagIDs.enumerated() {
                state.tags[tagID] = "Tag-\(index)"
            }
            state.definitions.append(.init(id: "def-note", instanceID: instance, fieldKey: "custom_note",
                                           label: "自定义", valueType: .text))
            var ids: [String] = []
            for i in 0..<fileCount {
                var resource = sampleResource
                resource.id.objectID = "obj-\(i)"
                resource.address.local.path = Data("/virtual/file-\(i).txt".utf8)
                resource.displayName = "file-\(i).txt"
                let id = "f\(i)"
                state.setFile(id, FileRecord(
                    resource: resource,
                    updatedMS: 1_000 + Int64(i),
                    tags: [tagIDs[i % tagIDs.count]],
                    fields: [.init(scope: .global, fieldKey: "custom_note", version: 1, value: .text("v\(i)"), updatedAt: .now)],
                    pending: true
                ))
                ids.append(id)
            }
            for c in 0..<20 {
                let start = c * 100
                let manual = Array(ids[start..<(start + 100)])
                state.albums.append(Album(
                    record: .with { $0.id = "album-\(c)"; $0.name = "Album \(c)" },
                    manual: manual
                ))
            }
        }

        let backupURL = folder.appending(path: "large.ndjson")
        let service = LibraryBackup(context: context)
        let categories: Set<LibraryBackupCategory> = [.identities, .tags, .collections, .attributes]
        try await service.export(categories, to: backupURL)

        let target = FolioContext(dataDirectory: folder.appending(path: "target"))
        let receiver = LibraryBackup(context: target)
        let archive = try LibraryBackupArchive(copying: backupURL)
        let start = ContinuousClock.now
        let preview = try await receiver.preview(archive, categories: categories)
        let applied = try await receiver.confirm(archive, categories: categories, preview: preview)
        let elapsed = start.duration(to: .now)
        #expect(applied.applied)
        #expect(elapsed < .seconds(15))
        let restored = await target.information.catalog
        #expect(restored.files.count == fileCount)
        #expect(restored.tags.count == 50)
        #expect(restored.albums.count == 20)
        #expect(restored.files["f42"]?.tags == [tagIDs[42]])
        #expect(restored.files["f42"]?.field("custom_note")?.value == .text("v42"))
        await #expect(throws: LibraryBackupFailure.self) {
            try await receiver.confirm(archive, categories: categories, preview: preview)
        }
    }
}
