import CryptoKit
import Foundation
import os

enum LibraryBackupCategory: String, CaseIterable, Codable, Sendable {
    case identities, tags, collections, attributes, manualOrder = "manual_order", records

    static let standard = Self.allCases.filter { $0 != .records }

    var title: String {
        switch self {
        case .identities: "文件身份与关联"
        case .tags: "标签"
        case .collections: "集合"
        case .attributes: "自定义属性"
        case .manualOrder: "手动顺序"
        case .records: "运行记录摘要"
        }
    }
}

enum LibraryBackupFailure: LocalizedError {
    case invalidArchive
    case noCategories
    case changedInstance

    var errorDescription: String? {
        switch self {
        case .invalidArchive: "无法识别此资料库数据备份。"
        case .noCategories: "请选择至少一个备份类别。"
        case .changedInstance: "资料库已变更。请重新选择备份并预览。"
        }
    }
}

/// Hold a private copy so confirmation uses exactly the bytes used for preview.
final class LibraryBackupArchive: Sendable {
    struct Manifest: Codable, Equatable, Sendable {
        let record: String
        let format: String
        let version: Int
        let instanceID: String
        let createdMS: UInt64
        let categories: [LibraryBackupCategory]

        enum CodingKeys: String, CodingKey {
            case record, format, version, categories
            case instanceID = "instance_id"
            case createdMS = "created_ms"
        }
    }

    struct VerifiedPayload: Sendable {
        let digest: String
        let rows: [LibraryRow]
    }

    private let directory: URL
    let file: URL
    let manifest: Manifest
    let name: String
    private let payloadCache = OSAllocatedUnfairLock<VerifiedPayload?>(initialState: nil)

    init(copying source: URL) throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw LibraryBackupFailure.invalidArchive
        }

        let header = try Self.readManifest(from: source)

        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "folio-restore-\(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        let file = directory.appending(path: "backup.ndjson")
        do {
            try files.copyItem(at: source, to: file)
            let copiedHeader = try Self.readManifest(from: file)
            guard copiedHeader == header else {
                throw LibraryBackupFailure.invalidArchive
            }
            self.directory = directory
            self.file = file
            self.manifest = header
            self.name = source.lastPathComponent
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    private static func readManifest(from url: URL) throws -> Manifest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let prefix = try handle.read(upToCount: 65_536), let end = prefix.firstIndex(of: 0x0a),
              let header = try? JSONDecoder().decode(Manifest.self, from: prefix[..<end]),
              header.record == "manifest", header.format == "folio-native-library", header.version == 1,
              !header.categories.isEmpty, Set(header.categories).count == header.categories.count else {
            throw LibraryBackupFailure.invalidArchive
        }
        return header
    }

    func verifiedPayload(cancellation: CancellationFlag) throws -> VerifiedPayload {
        if let cached = payloadCache.withLock({ $0 }) {
            return cached
        }
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.last == 10, let endIndex = bytes.dropLast().lastIndex(of: 10) else {
            throw LibraryBackupFailure.invalidArchive
        }
        let decoder = JSONDecoder()
        let payload = bytes[...endIndex]
        let digest = SHA256.hash(data: payload).hex
        guard let end = try? decoder.decode(ArchiveEnd.self, from: bytes[(endIndex + 1)...]),
              end.record == "end", end.sha256 == digest else {
            throw LibraryBackupFailure.invalidArchive
        }
        let allowed = Set(manifest.categories)
        var rows: [LibraryRow] = []
        var start = payload.startIndex
        for newline in payload.indices where payload[newline] == 10 {
            defer { start = newline + 1 }
            if start == payload.startIndex { continue }
            try cancellation.check()
            guard let row = try? decoder.decode(LibraryRow.self, from: payload[start..<newline]),
                  !row.id.isEmpty, allowed.contains(row.table) else {
                throw LibraryBackupFailure.invalidArchive
            }
            rows.append(row)
        }
        guard rows.count == end.rowCount else { throw LibraryBackupFailure.invalidArchive }
        let verified = VerifiedPayload(digest: digest, rows: rows)
        payloadCache.withLock { $0 = verified }
        return verified
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
struct LibraryBackup {
    let context: FolioContext

    func export(_ categories: Set<LibraryBackupCategory>, to destination: URL) async throws {
        let history = categories.contains(.records) ? try await context.operations.history() : []
        try await context.information.export(categories, history: history, to: destination)
    }

    func preview(_ archive: LibraryBackupArchive, categories: Set<LibraryBackupCategory>) async throws
        -> BackupRestoreReport {
        try await context.information.restore(archive, categories: categories)
    }

    func confirm(_ archive: LibraryBackupArchive, categories: Set<LibraryBackupCategory>,
                 preview: BackupRestoreReport) async throws -> BackupRestoreReport {
        try await context.information.restore(archive, categories: categories, confirmation: preview)
    }
}

struct LibraryRow: Codable, Sendable {
    let table: LibraryBackupCategory
    let id: String
    let value: Content

    enum Content: Codable, Sendable {
        case identity(FolioResource, Int64, Bool)
        case tag(String)
        case attached(Set<String>)
        case collection(Album)
        case definition(AttributeDefinitionRecord)
        case fields([AttributeFieldState])
        case order([String])
        case record(Data)
    }
}

private struct ArchiveEnd: Codable {
    let record: String
    let rowCount: Int
    let sha256: String
}

private extension SHA256.Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

extension FileInformation {
    func export(_ categories: Set<LibraryBackupCategory>, history: [FolioHistoryRecord], to destination: URL) throws {
        guard !categories.isEmpty else { throw LibraryBackupFailure.noCategories }
        try open()
        let files = FileManager.default
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: staging) }
        let partial = staging.appending(path: "backup.ndjson")
        guard files.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw InformationError.unavailable
        }
        let output = try FileHandle(forWritingTo: partial)
        defer { try? output.close() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        var count = 0
        func write<V: Encodable>(_ value: V) throws {
            try Task.checkCancellation()
            var data = try encoder.encode(value)
            data.append(10)
            try output.write(contentsOf: data)
            hash.update(data: data)
        }
        func row(_ table: LibraryBackupCategory, _ id: String, _ value: LibraryRow.Content) throws {
            try write(LibraryRow(table: table, id: id, value: value))
            count += 1
        }
        let selected = LibraryBackupCategory.allCases.filter(categories.contains)
        try write(LibraryBackupArchive.Manifest(record: "manifest", format: "folio-native-library", version: 1,
            instanceID: source.instanceID, createdMS: UInt64(Date.now.timeIntervalSince1970 * 1_000), categories: selected))
        for table in selected {
            switch table {
            case .identities:
                for (id, file) in catalog.files {
                    try row(table, id, .identity(file.resource, file.updatedMS, file.pending))
                }
            case .tags:
                for (id, name) in catalog.tags { try row(table, id, .tag(name)) }
                for (id, file) in catalog.files where !file.tags.isEmpty { try row(table, id, .attached(file.tags)) }
            case .collections:
                for var album in catalog.albums {
                    album.manual.sort()
                    try row(table, album.record.id, .collection(album))
                }
            case .attributes:
                for definition in catalog.definitions { try row(table, definition.id, .definition(definition)) }
                for (id, file) in catalog.files where !file.fields.isEmpty { try row(table, id, .fields(file.fields)) }
            case .manualOrder:
                for album in catalog.albums where !album.manual.isEmpty {
                    try row(table, album.record.id, .order(album.manual))
                }
            case .records:
                var summaries = catalog.summaries
                for item in history { summaries[item.job.summary.jobID] = try encoder.encode(item.job.summary) }
                for (id, data) in summaries { try row(table, id, .record(data)) }
            }
        }
        let checksum = hash.finalize().hex
        try write(ArchiveEnd(record: "end", rowCount: count, sha256: checksum))
        try output.synchronize()
        try output.close()
        try Task.checkCancellation()
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: partial, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: partial, to: destination)
        }
    }

    func restore(_ archive: LibraryBackupArchive, categories: Set<LibraryBackupCategory>,
                 confirmation: BackupRestoreReport? = nil) async throws -> BackupRestoreReport {
        guard !categories.isEmpty, categories.isSubset(of: Set(archive.manifest.categories)) else {
            throw LibraryBackupFailure.noCategories
        }
        let verified = try await BackgroundIO.run { flag in
            try archive.verifiedPayload(cancellation: flag)
        }
        try Task.checkCancellation()
        try open()
        let decoder = JSONDecoder()
        var state = catalog
        var report = BackupRestoreReport()
        report.sourceInstanceID = archive.manifest.instanceID
        report.targetInstanceID = source.instanceID
        report.createdMs = archive.manifest.createdMS
        let selected = LibraryBackupCategory.allCases.filter(categories.contains)
        let selectedIndex = Dictionary(uniqueKeysWithValues: selected.enumerated().map { ($0.element, $0.offset) })
        report.categories = selected.map { table in .with { $0.category = table } }

        func normalizeTag(_ name: String) -> String {
            name.folding(options: .caseInsensitive, locale: .current)
        }

        var activeResourceIDs = Set<FolioResourceID>()
        activeResourceIDs.reserveCapacity(state.files.count)
        for file in state.files.values where !file.pending {
            activeResourceIDs.insert(file.resource.id)
        }
        var normalizedTagNames = Set<String>(state.tags.values.map(normalizeTag))
        var albumIndexByID = [String: Int]()
        albumIndexByID.reserveCapacity(state.albums.count)
        var albumManualSets = [String: Set<String>]()
        albumManualSets.reserveCapacity(state.albums.count)
        for (offset, album) in state.albums.enumerated() {
            albumIndexByID[album.record.id] = offset
            albumManualSets[album.record.id] = Set(album.manual)
        }
        var definitionByScopeKey = [DefinitionLookupKey: AttributeDefinitionRecord]()
        definitionByScopeKey.reserveCapacity(state.definitions.count)
        var definitionIDs = Set<String>()
        definitionIDs.reserveCapacity(state.definitions.count)
        for definition in state.definitions {
            definitionByScopeKey[DefinitionLookupKey(scope: definition.scope, fieldKey: definition.fieldKey)] = definition
            definitionIDs.insert(definition.id)
        }

        var restoredAlbums = Set<String>()
        for row in verified.rows {
            try Task.checkCancellation()
            guard let i = selectedIndex[row.table] else { continue }
            var result = report.categories[i]
            var issue: FolioRestoreBackupIssue.Kind?
            let id = row.id
            switch (row.table, row.value) {
            case let (.identities, .identity(saved, updated, pending)):
                try saved.validate()
                var resource = saved
                resource.id.source = source
                if let file = state.files[id] {
                    if file.resource.id == resource.id { result.unchanged += 1 }
                    else { issue = .existingConflict }
                } else {
                    let verify = report.sourceInstanceID == source.instanceID && !pending &&
                        !activeResourceIDs.contains(resource.id)
                    state.setFile(id, FileRecord(resource: resource, updatedMS: updated, pending: !verify))
                    if state.current(id) == nil {
                        state.updateRecord(id) { $0.pending = true }
                        issue = .pendingIdentity
                    } else {
                        activeResourceIDs.insert(resource.id)
                    }
                    result.inserted += 1
                }
            case let (.tags, .tag(name)):
                guard !name.isEmpty else { throw LibraryBackupFailure.invalidArchive }
                let folded = normalizeTag(name)
                if let old = state.tags[id] {
                    if old == name { result.unchanged += 1 } else { issue = .existingConflict }
                } else if normalizedTagNames.contains(folded) {
                    issue = .existingConflict
                } else {
                    state.tags[id] = name
                    normalizedTagNames.insert(folded)
                    result.inserted += 1
                }
            case let (.tags, .attached(tags)):
                if let existing = state.files[id], tags.allSatisfy({ state.tags[$0] != nil }) {
                    if existing.tags.isSuperset(of: tags) {
                        result.unchanged += 1
                    } else {
                        state.updateRecord(id) { $0.tags.formUnion(tags) }
                        result.inserted += 1
                    }
                } else { issue = .missingReference }
            case let (.collections, .collection(album)):
                let manualSet = Set(album.manual)
                guard album.record.id == id, !album.record.name.isEmpty,
                      manualSet.count == album.manual.count else { throw LibraryBackupFailure.invalidArchive }
                if album.record.hasPredicateJson { _ = try LibraryRule(album.record.predicateJson) }
                if let existingIndex = albumIndexByID[id] {
                    let old = state.albums[existingIndex]
                    if old.record == album.record && albumManualSets[id] == manualSet { result.unchanged += 1 }
                    else { issue = .existingConflict }
                } else if (album.record.hasParentID && albumIndexByID[album.record.parentID] == nil)
                            || !album.manual.allSatisfy({ state.files[$0] != nil }) {
                    issue = .missingReference
                } else {
                    albumIndexByID[id] = state.albums.count
                    albumManualSets[id] = manualSet
                    state.albums.append(album)
                    restoredAlbums.insert(id)
                    result.inserted += 1
                }
            case let (.attributes, .definition(definition)):
                guard definition.id == id, !definition.fieldKey.isEmpty else { throw LibraryBackupFailure.invalidArchive }
                let lookupKey = DefinitionLookupKey(scope: definition.scope, fieldKey: definition.fieldKey)
                if case let .collectionMember(project) = definition.scope,
                   albumIndexByID[project] == nil {
                    issue = .missingReference
                } else if let old = definitionByScopeKey[lookupKey] {
                    if old.id == id || (old.valueType == definition.valueType && ["rating", "notes"].contains(old.fieldKey)) {
                        result.unchanged += 1
                    } else { issue = .existingConflict }
                } else if definitionIDs.contains(id) {
                    issue = .existingConflict
                } else {
                    let created = AttributeDefinitionRecord(
                        id: id, instanceID: source.instanceID, scope: definition.scope, fieldKey: definition.fieldKey,
                        label: definition.label, valueType: definition.valueType, description: definition.description,
                        readOnly: definition.readOnly, isMultiline: definition.isMultiline, options: definition.options,
                        formulaExpression: definition.formulaExpression, updatedUnixMillis: definition.updatedUnixMillis)
                    state.definitions.append(created)
                    definitionByScopeKey[lookupKey] = created
                    definitionIDs.insert(id)
                    result.inserted += 1
                }
            case let (.attributes, .fields(fields)):
                if var file = state.files[id] {
                    var fieldMap = [DefinitionLookupKey: AttributeFieldState]()
                    fieldMap.reserveCapacity(file.fields.count + fields.count)
                    for existing in file.fields {
                        fieldMap[DefinitionLookupKey(scope: existing.scope, fieldKey: existing.fieldKey)] = existing
                    }
                    var mutated = false
                    for field in fields {
                        let lookupKey = DefinitionLookupKey(scope: field.scope, fieldKey: field.fieldKey)
                        guard let def = definitionByScopeKey[lookupKey] else {
                            issue = .missingReference
                            continue
                        }
                        if case let .collectionMember(project) = field.scope {
                            guard let albumIndex = albumIndexByID[project] else {
                                issue = .missingReference
                                continue
                            }
                            let album = state.albums[albumIndex]
                            let isManual = albumManualSets[project]?.contains(id) == true
                            guard !album.excluded.contains(id), album.record.hasPredicateJson || isManual else {
                                issue = .missingReference
                                continue
                            }
                        }
                        if case let .relation(target) = field.value {
                            let exists = target.kind == .file ? state.files[target.id] != nil :
                                albumIndexByID[target.id] != nil
                            guard exists else { issue = .missingReference; continue }
                        }
                        if let value = field.value { _ = try AttributeValueValidator.validate(value, definition: def) }
                        if let old = fieldMap[lookupKey] {
                            if old == field { result.unchanged += 1 } else { issue = .existingConflict }
                        } else {
                            file.fields.append(field)
                            fieldMap[lookupKey] = field
                            mutated = true
                            result.inserted += 1
                        }
                    }
                    if mutated {
                        state.setFile(id, file)
                    }
                } else { issue = .missingReference }
            case let (.manualOrder, .order(order)):
                if let index = albumIndexByID[id],
                   order.count == state.albums[index].manual.count,
                   Set(order) == albumManualSets[id] {
                    if order == state.albums[index].manual { result.unchanged += 1 }
                    else if restoredAlbums.contains(id) { state.albums[index].manual = order; result.inserted += 1 }
                    else { issue = .existingConflict }
                } else { issue = .missingReference }
            case let (.records, .record(data)):
                guard try decoder.decode(FolioJobSummary.self, from: data).jobID == id else {
                    throw LibraryBackupFailure.invalidArchive
                }
                if state.summaries[id] == nil { state.summaries[id] = data; result.inserted += 1 }
                else { result.unchanged += 1 }
            default: throw LibraryBackupFailure.invalidArchive
            }
            if let issue {
                if issue != .pendingIdentity { result.skipped += 1 }
                report.issueCount += 1
                if report.issues.count < 100 {
                    report.issues.append(.with { $0.table = row.table.title; $0.kind = issue; $0.recordID = id })
                }
            }
            report.categories[i] = result
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let token = try encoder.encode(report) + Data("\(revision):\(verified.digest)".utf8)
        report.previewDigest = SHA256.hash(data: token).hex
        if let confirmation {
            guard report == confirmation else { throw LibraryBackupFailure.changedInstance }
            try Task.checkCancellation()
            state.rebuildCachesIfNeeded()
            try change { $0 = state }
            report.applied = true
        }
        return report
    }
}
