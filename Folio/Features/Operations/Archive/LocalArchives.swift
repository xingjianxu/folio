import CryptoKit
import Darwin
import Foundation

/// An address is valid only while its enclosing files still have their
/// observed versions. Materialized nested and multipart inputs are private.
/// All blocking 7-Zip, POSIX, and hashing work runs on `BlockingIO` pools so
/// browsing one archive never stalls behind creation or extraction of another.
actor LocalArchives {
    struct Member: Sendable {
        let file: FolioResource
        let path: String
    }

    final class Catalog: Sendable {
        let id: String
        let format: String
        let choice: ArchiveEncoding
        let encoding: String
        let input: URL
        let temporary: URL?
        let origins: [URL: String]
        let depth: Int
        let used: UInt64
        let version: UInt64
        let members: [String: Member]
        let children: [String: [String]]

        init(
            id: String,
            format: String,
            choice: ArchiveEncoding,
            encoding: String,
            input: URL,
            temporary: URL? = nil,
            origins: [URL: String],
            depth: Int,
            used: UInt64,
            version: UInt64,
            members: [String: Member],
            children: [String: [String]]
        ) {
            self.id = id
            self.format = format
            self.choice = choice
            self.encoding = encoding
            self.input = input
            self.temporary = temporary
            self.origins = origins
            self.depth = depth
            self.used = used
            self.version = version
            self.members = members
            self.children = children
        }

        func reader(password: String = "") throws -> ArchiveReader {
            try ArchiveReader(input, password: password, encoding: choice,
                              scratchLimit: depth == 0 ? .max : (128 << 20) - used)
        }

        func verify() throws {
            for (file, version) in origins where (try? LocalFiles.version(at: file)) != version {
                throw ActionFailure.rejected("压缩包已变化，请重新打开。")
            }
        }

        deinit {
            if let temporary { unlink(temporary.path) }
        }
    }

    private let source: FolioSourceKey
    private var catalogs: [String: Catalog] = [:]
    private var recent: [String] = []

    init(source: FolioSourceKey) { self.source = source }

    private func store(_ catalog: Catalog) {
        catalogs[catalog.id] = catalog
        recent.removeAll { $0 == catalog.id }
        recent.append(catalog.id)
        while recent.count > 12 {
            catalogs[recent.removeFirst()] = nil
        }
    }

    private static func buildCatalog(
        id: String,
        source: FolioSourceKey,
        url: URL,
        origins: [URL: String],
        depth: Int,
        used: UInt64,
        temporary: URL? = nil,
        name: String,
        writable: Bool,
        encoding: ArchiveEncoding,
        password: String = ""
    ) throws -> Catalog {
        let scratchLimit: UInt64 = depth == 0 ? .max : (128 << 20) - used
        let reader = try ArchiveReader(url, password: password, encoding: encoding, scratchLimit: scratchLimit)
        let format = reader.format
        guard !format.isEmpty else { throw ArchiveReader.invalid }
        let resolvedEncoding = format == "ZIP" ? reader.encoding.rawValue : "Unicode"
        var entries = [String: ArchiveReader.Entry]()
        var sharedBlocks = Set<UInt32>()
        var layout = ArchiveLayout()
        var editable = writable
        while let item = try reader.next() {
            try layout.insert(item.path, folder: item.directory)
            if item.locked || (!item.directory && !item.readable) { editable = false }
            // 7-Zip reports a solid block's total size on its first member
            // and no size on subsequent members. None has an individual size.
            if let block = item.block, item.packed == nil { sharedBlocks.insert(block) }
            entries[item.path] = item
        }
        editable = editable && format == "ZIP"

        let version = UInt64.random(in: 1...UInt64.max)
        var members: [String: Member] = [:]
        var children: [String: [String]] = [:]
        let folders = layout.folders
        let paths = folders.union(entries.keys)
        for path in paths {
            try BlockingIO.checkCancellation()
            let folder = folders.contains(path)
            let full = folder ? path + "/" : path
            var file = FolioResource()
            file.id.source = source
            let stable = Data("\(id):\(version):\(full)".utf8)
            file.id.objectID = "archive:" + Data(SHA256.hash(data: stable)).base64EncodedString()
            file.address.archiveMember.archiveID = id
            file.address.archiveMember.member = Data(full.utf8)
            file.displayName = path.isEmpty ? name : (path as NSString).lastPathComponent
            file.isHidden = file.displayName.hasPrefix(".")
            file.capabilities.list = folder
            file.capabilities.read = entries[path]?.readable == true || folder
            file.capabilities.write = editable
            if let modified = entries[path]?.modifiedUnixMillis { file.modifiedUnixMillis = modified }
            if !folder, let entry = entries[path] {
                file.sizeBytes = entry.size
                if entry.block.map(sharedBlocks.contains) != true { file.archivePackedBytes = entry.packed }
            }
            file.archiveEncrypted = reader.headerEncrypted || entries[path]?.locked == true
            members[path] = Member(file: file, path: path)
            if !path.isEmpty {
                children[(path as NSString).deletingLastPathComponent, default: []].append(path)
            }
        }
        for item in entries.values where item.locked {
            var parent = (item.path as NSString).deletingLastPathComponent
            while true {
                if var existing = members[parent] {
                    var updatedFile = existing.file
                    updatedFile.archiveEncrypted = true
                    existing = Member(file: updatedFile, path: existing.path)
                    members[parent] = existing
                }
                if parent.isEmpty { break }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        let catalog = Catalog(
            id: id,
            format: format,
            choice: encoding,
            encoding: resolvedEncoding,
            input: url,
            temporary: temporary,
            origins: origins,
            depth: depth,
            used: used,
            version: version,
            members: members,
            children: children
        )
        try catalog.verify()
        return catalog
    }

    private func resolveCatalog(_ id: String, originID: String? = nil,
                                encoding: ArchiveEncoding = .automatic) async throws -> Catalog {
        if let cached = catalogs[id] {
            try await BlockingIO.run(queue: .archiveRead) { try cached.verify() }
            return cached
        }
        let snapshot = Array(catalogs.values)
        let targetID = originID ?? id
        guard let found = snapshot.compactMap({ outer -> (Catalog, Member)? in
            outer.members.values.first { $0.file.id.objectID == targetID }.map { (outer, $0) }
        }).first else {
            throw ActionFailure.rejected("压缩包已变化，请重新打开。")
        }
        let (outer, nestedMember) = found
        let currentSource = source
        let built = try await BlockingIO.run(queue: .archiveRead) { () -> Catalog in
            try outer.verify()
            guard outer.depth < 3, nestedMember.file.archiveEncrypted == false, nestedMember.file.hasSizeBytes,
                  nestedMember.file.sizeBytes <= (128 << 20) - outer.used else {
                throw DirectoryFailure(.unsupported)
            }
            let bytes = try outer.reader().read(nestedMember.path, limit: (128 << 20) - outer.used)
            let temp = URL.temporaryDirectory.appending(path: "folio-nested-\(UUID().uuidString)")
            do {
                try FileTransfer.write(bytes, to: temp)
                return try Self.buildCatalog(
                    id: id,
                    source: currentSource,
                    url: temp,
                    origins: outer.origins,
                    depth: outer.depth + 1,
                    used: outer.used + UInt64(bytes.count),
                    temporary: temp,
                    name: nestedMember.file.displayName,
                    writable: false,
                    encoding: encoding
                )
            } catch {
                unlink(temp.path)
                throw error
            }
        }
        store(built)
        return built
    }

    private func resolveMember(_ reference: FolioActionSource) async throws -> (Catalog, Member) {
        let address = reference.address.archiveMember
        let catalog = try await resolveCatalog(address.archiveID)
        let path = String(decoding: address.member, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let member = catalog.members[path], member.file.archiveSource == reference else {
            throw ActionFailure.rejected("压缩包成员已变化，请重新打开。")
        }
        return (catalog, member)
    }

    func inspect(_ resource: FolioResource, preview: Bool, password: String,
                 openAs encoding: ArchiveEncoding? = nil) async throws -> FolioArchiveInspection {
        guard resource.id.source == source else { throw ArchiveReader.invalid }
        let catalog: Catalog
        let item: Member
        // Different windows and queued operations must keep their own decoded
        // paths. Never share an unlocked header listing with a later open.
        let choice = encoding ?? .automatic
        let originID = resource.id.objectID
        var id = choice == .automatic ? originID : originID + ":" + choice.rawValue
        if !password.isEmpty { id = UUID().uuidString }
        let currentSource = source

        if case .local = resource.address.value {
            let cached = catalogs[id]
            let validCached: Catalog?
            if let cached {
                validCached = try? await BlockingIO.run(queue: .archiveRead) {
                    try cached.verify()
                    return cached
                }
            } else {
                validCached = nil
            }
            if let validCached {
                catalog = validCached
            } else {
                let split = ["zip.001", "7z.001"].contains(resource.archiveSuffix ?? "")
                let catalogID = id
                let built = try await BlockingIO.run(queue: .archiveRead) { () -> Catalog in
                    let url = try LocalFiles.resolve(resource.archiveSource)
                    if split {
                        let joined = try Self.joinParts(url)
                        do {
                            return try Self.buildCatalog(
                                id: catalogID,
                                source: currentSource,
                                url: joined.temp,
                                origins: joined.inputs,
                                depth: 0,
                                used: 0,
                                temporary: joined.temp,
                                name: resource.displayName,
                                writable: false,
                                encoding: choice,
                                password: password
                            )
                        } catch {
                            unlink(joined.temp.path)
                            throw error
                        }
                    } else {
                        let version = try LocalFiles.version(at: url)
                        return try Self.buildCatalog(
                            id: catalogID,
                            source: currentSource,
                            url: url,
                            origins: [url: version],
                            depth: 0,
                            used: 0,
                            name: resource.displayName,
                            writable: resource.capabilities.write,
                            encoding: choice,
                            password: password
                        )
                    }
                }
                store(built)
                catalog = built
            }
            guard let root = catalog.members[""] else { throw ArchiveReader.invalid }
            item = root
        } else if encoding != nil {
            _ = try await resolveMember(resource.archiveSource)
            catalog = try await resolveCatalog(id, originID: originID, encoding: choice)
            guard let root = catalog.members[""] else { throw ArchiveReader.invalid }
            item = root
        } else {
            (catalog, item) = try await resolveMember(resource.archiveSource)
        }

        let content: Data?
        if preview {
            content = try await BlockingIO.run(queue: .archiveRead) {
                let data = try catalog.reader(password: password).read(item.path, limit: 3 << 20)
                try catalog.verify()
                return data
            }
        } else {
            content = nil
        }

        var inspection = FolioArchiveInspection()
        inspection.member = item.file
        inspection.format = catalog.format
        inspection.encoding = catalog.encoding
        inspection.encodingChoice = catalog.choice
        inspection.requiresPassword = item.file.archiveEncrypted == true
        if let ratio = item.file.archiveCompressionRatio { inspection.compressionRatio = ratio }
        if let content { inspection.content = content }
        return inspection
    }

    func page(_ query: DirectoryPageQuery) async throws -> FolioDirectoryPage {
        guard query.location.source == source else { throw DirectoryFailure(.accessDenied) }
        let address = query.location.address.archiveMember
        let catalog = try await resolveCatalog(address.archiveID)
        return try await BlockingIO.run(queue: .archiveRead) {
            let path = String(decoding: address.member, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let folder = catalog.members[path], folder.file.capabilities.list,
                  !query.window.hasExpectedVersion || query.window.expectedVersion == catalog.version else {
                throw DirectoryFailure(.staleResult)
            }
            let filter = try DirectoryFilter(query, at: nil)
            let children = (catalog.children[path] ?? []).compactMap { catalog.members[$0]?.file }
                .compactMap(filter.match)
                .sorted { $0.resource.displayName.localizedStandardCompare($1.resource.displayName) == (query.order == .ascending ? .orderedAscending : .orderedDescending) }
            var page = FolioDirectoryPage()
            page.directory = folder.file
            page.version = catalog.version
            page.total = Int64(children.count)
            page.offset = min(page.total, query.window.offset)
            page.entries = Array(children.dropFirst(Int(page.offset)).prefix(Int(query.window.limit)))
            return page
        }
    }

    func extract(_ input: FolioActionSource, to destination: URL, password: String) async throws {
        let (catalog, item) = try await resolveMember(input)
        let staged = try await BlockingIO.run(queue: .archiveWrite) { () -> (URL, FileTransfer.StagingEntry) in
            let temp = FileTransfer.staging(at: destination)
            let files = FileManager.default
            let directory = item.file.capabilities.list
            let prefix = item.path.isEmpty ? "" : item.path + "/"
            if directory {
                try files.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            var staging = directory ? try FileTransfer.StagingEntry(temp) : nil
            var handoff = false
            defer { if !handoff { staging?.cleanUp() } }

            let reader = try catalog.reader(password: password)
            var found = false
            while let entry = try reader.next() {
                try BlockingIO.checkCancellation()
                if directory {
                    guard entry.path.hasPrefix(prefix) else { continue }
                } else if entry.path != item.path {
                    continue
                }
                let leaf = directory ? String(entry.path.dropFirst(prefix.count)) : ""
                let target = directory ? temp.appending(path: leaf) : temp
                let parent = entry.directory ? target : target.deletingLastPathComponent()
                if directory {
                    try files.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                }
                if !entry.directory {
                    let descriptor = open(target.path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_EXCL | O_CLOEXEC, 0o600)
                    guard descriptor >= 0 else { throw LocalFiles.error() }
                    var closed = false
                    defer { if !closed { close(descriptor) } }
                    if !directory {
                        let entryStage = try FileTransfer.StagingEntry(temp)
                        var entryHandedOff = false
                        defer { if !entryHandedOff { entryStage.cleanUp() } }
                        try reader.stream(entry) { buffer in
                            try POSIXIO.writeAll(fd: descriptor, buffer: buffer)
                        }
                        guard close(descriptor) == 0 else {
                            closed = true
                            throw LocalFiles.error()
                        }
                        closed = true
                        staging = entryStage
                        entryHandedOff = true
                    } else {
                        try reader.stream(entry) { buffer in
                            try POSIXIO.writeAll(fd: descriptor, buffer: buffer)
                        }
                        guard close(descriptor) == 0 else {
                            closed = true
                            throw LocalFiles.error()
                        }
                        closed = true
                    }
                }
                found = true
            }
            guard directory || found else { throw ArchiveReader.invalid }
            try catalog.verify()
            guard let readyStage = staging else { throw ArchiveReader.invalid }
            handoff = true
            return (temp, readyStage)
        }
        var stage = staged.1
        do {
            try await FileTransfer.publishAsync(staged.0, to: destination)
            stage.disarm()
        } catch {
            let cleanup = stage
            await BlockingIO.runNoThrow(queue: .archiveWrite) { cleanup.cleanUp() }
            throw error
        }
    }

    func editingTarget(_ input: FolioActionSource) async throws -> URL {
        let (catalog, entry) = try await resolveMember(input)
        guard entry.file.capabilities.write, catalog.depth == 0 else { throw ArchiveReader.invalid }
        return catalog.input
    }

    func perform(_ action: FileActionPlan, index: Int, target: URL?, password: String) async throws
        -> (url: URL, adjustedNames: Bool) {
        if action.kind == .createArchive {
            guard let target else { throw ArchiveReader.invalid }
            let sources = action.archiveOptions.perDirectory ? [action.sources[index]] : action.sources
            let quick = action.archiveOptions.quickZIP == true
            let destination = target.deletingLastPathComponent()
            let splitVolumeBytes = action.archiveOptions.volumeBytes

            let built = try await BlockingIO.run(queue: .archiveWrite) {
                () -> (temp: URL, stage: FileTransfer.StagingEntry, adjustedNames: Bool) in
                if quick {
                    for input in sources where input.address.local.kind == .directory {
                        var relation = FileManager.URLRelationship.other
                        try FileManager.default.getRelationship(&relation, ofDirectoryAt: LocalFiles.resolve(input), toItemAt: destination)
                        guard relation == .other else { throw ActionFailure.rejected("不能将文件夹压缩到自身或其子目录。") }
                    }
                }
                let temp = FileTransfer.staging(at: target)
                let writer = try ArchiveWriter(temp, options: action.archiveOptions, password: password)
                let stage = try FileTransfer.StagingEntry(temp)
                var handoff = false
                defer { if !handoff { stage.cleanUp() } }
                for input in sources {
                    let url = try LocalFiles.resolve(input)
                    guard quick || !target.resolvingSymlinksInPath().path.hasPrefix(url.resolvingSymlinksInPath().path + "/") else {
                        throw ArchiveReader.invalid
                    }
                    try writer.append(url, path: url.lastPathComponent)
                }
                try writer.closeAndVerify(temp, password: password)
                try writer.closeStaging()
                if splitVolumeBytes > 0 && !quick {
                    let split = try Self.stageSplit(temp, into: target, volumeBytes: splitVolumeBytes)
                    stage.cleanUp()
                    handoff = true
                    return (split.temp, split.stage, false)
                }
                handoff = true
                return (temp, stage, writer.adjustedNames)
            }

            var stage = built.stage
            do {
                if quick {
                    var number = 1
                    while true {
                        let name = WindowsZIPNames.numbered(target.lastPathComponent, number)
                        let output = destination.appending(component: name, directoryHint: .notDirectory)
                        if try await FileTransfer.publishIfVacantAsync(built.temp, to: output) {
                            stage.disarm()
                            return (output, built.adjustedNames)
                        }
                        number += 1
                    }
                } else {
                    try await FileTransfer.publishAsync(built.temp, to: target)
                    stage.disarm()
                    return (target, false)
                }
            } catch {
                let cleanup = stage
                await BlockingIO.runNoThrow(queue: .archiveWrite) { cleanup.cleanUp() }
                throw error
            }
        }

        let (catalog, first) = try await resolveMember(action.sources[0])
        guard first.file.capabilities.write, catalog.depth == 0, let version = catalog.origins[catalog.input] else {
            throw ArchiveReader.invalid
        }
        var selected = Set<String>()
        for reference in action.sources where !reference.address.archiveMember.member.isEmpty {
            let (origin, item) = try await resolveMember(reference)
            guard origin === catalog else { throw ArchiveReader.invalid }
            selected.insert(item.path)
        }
        let selectedPaths = selected
        let built = try await BlockingIO.run(queue: .archiveWrite) { () -> (URL, FileTransfer.StagingEntry) in
            let temp = FileTransfer.staging(at: catalog.input)
            let writer = try ArchiveWriter(temp, options: .init(), password: "")
            let stage = try FileTransfer.StagingEntry(temp)
            var handoff = false
            defer { if !handoff { stage.cleanUp() } }
            let reader = try catalog.reader()
            while let entry = try reader.next() {
                try BlockingIO.checkCancellation()
                var path = entry.path
                if selectedPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                    if action.kind == .removeFromArchive { continue }
                    if action.kind == .renameArchiveMember {
                        let parent = (first.path as NSString).deletingLastPathComponent
                        path = (parent.isEmpty ? "" : parent + "/") + action.name + path.dropFirst(first.path.count)
                    }
                }
                try writer.append(entry, from: reader, path: path)
            }
            if action.kind == .addToArchive {
                let input = try LocalFiles.resolve(action.sources[1])
                let name = (first.path.isEmpty ? "" : first.path + "/") + input.lastPathComponent
                guard !catalog.input.path.hasPrefix(input.path + "/"), input.path != catalog.input.path else {
                    throw ArchiveReader.invalid
                }
                try writer.append(input, path: name)
            }
            try writer.closeAndVerify(temp, password: "")
            try writer.closeStaging()
            handoff = true
            return (temp, stage)
        }
        var stage = built.1
        do {
            try await FileTransfer.publishAsync(built.0, to: catalog.input, replacing: version)
            stage.disarm()
            catalogs[catalog.id] = nil
            return (catalog.input, false)
        } catch {
            let cleanup = stage
            await BlockingIO.runNoThrow(queue: .archiveWrite) { cleanup.cleanUp() }
            throw error
        }
    }
}
