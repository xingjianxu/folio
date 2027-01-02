import CryptoKit
import Foundation

/// An address is valid only while its enclosing files still have their
/// observed versions. Materialized nested and multipart inputs are private.
actor LocalArchives {
    struct Member {
        var file: FolioResource
        let path: String
    }

    final class Catalog {
        let id: String
        var format = ""
        var choice = ArchiveEncoding.automatic
        var encoding = ""
        let input: URL
        let temporary: URL?
        let origins: [URL: String]
        let depth: Int
        let used: UInt64
        let version: UInt64
        var members: [String: Member] = [:]
        var children: [String: [String]] = [:]

        init(id: String, url: URL, original: [URL: String], depth: Int, used: UInt64, temporary: URL? = nil) {
            self.id = id
            input = url
            origins = original
            self.depth = depth
            self.used = used
            self.temporary = temporary
            version = UInt64.random(in: 1...UInt64.max)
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

    private func register(_ catalog: Catalog, name: String, writable: Bool,
                          encoding: ArchiveEncoding, password: String = "") throws {
        catalog.choice = encoding
        let reader = try catalog.reader(password: password)
        catalog.encoding = reader.format == "ZIP" ? reader.encoding.rawValue : "Unicode"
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
        catalog.format = reader.format
        guard !catalog.format.isEmpty else { throw ArchiveReader.invalid }
        editable = editable && catalog.format == "ZIP"

        let folders = layout.folders
        let paths = folders.union(entries.keys)
        for path in paths {
            try Task.checkCancellation()
            let folder = folders.contains(path)
            let full = folder ? path + "/" : path
            var file = FolioResource()
            file.id.source = source
            let stable = Data("\(catalog.id):\(catalog.version):\(full)".utf8)
            file.id.objectID = "archive:" + Data(SHA256.hash(data: stable)).base64EncodedString()
            file.address.archiveMember.archiveID = catalog.id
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
            catalog.members[path] = Member(file: file, path: path)
            if !path.isEmpty { catalog.children[(path as NSString).deletingLastPathComponent, default: []].append(path) }
        }
        for item in entries.values where item.locked {
            var parent = (item.path as NSString).deletingLastPathComponent
            while true {
                catalog.members[parent]?.file.archiveEncrypted = true
                if parent.isEmpty { break }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        try catalog.verify()
        catalogs[catalog.id] = catalog
        recent.removeAll { $0 == catalog.id }
        recent.append(catalog.id)
        while recent.count > 12 { catalogs[recent.removeFirst()] = nil }
    }

    private func catalog(_ id: String, originID: String? = nil, encoding: ArchiveEncoding = .automatic) throws -> Catalog {
        if let cached = catalogs[id] { try cached.verify(); return cached }
        // A nested archive uses the enclosing member's ID as its root.
        for outer in catalogs.values {
            guard let member = outer.members.values.first(where: { $0.file.id.objectID == (originID ?? id) }) else { continue }
            try outer.verify()
            guard outer.depth < 3, member.file.archiveEncrypted == false, member.file.hasSizeBytes,
                  member.file.sizeBytes <= (128 << 20) - outer.used else { throw DirectoryFailure(.unsupported) }
            let bytes = try outer.reader().read(member.path, limit: (128 << 20) - outer.used)
            let temp = URL.temporaryDirectory.appending(path: "folio-nested-\(UUID().uuidString)")
            let catalog = Catalog(id: id, url: temp, original: outer.origins, depth: outer.depth + 1,
                                  used: outer.used + UInt64(bytes.count), temporary: temp)
            try FileTransfer.write(bytes, to: temp)
            try register(catalog, name: member.file.displayName, writable: false, encoding: encoding)
            return catalog
        }
        throw ActionFailure.rejected("压缩包已变化，请重新打开。")
    }

    private func member(_ reference: FolioActionSource) throws -> (Catalog, Member) {
        let address = reference.address.archiveMember
        let catalog = try catalog(address.archiveID)
        let path = String(decoding: address.member, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let member = catalog.members[path], member.file.archiveSource == reference else {
            throw ActionFailure.rejected("压缩包成员已变化，请重新打开。")
        }
        return (catalog, member)
    }

    func inspect(_ resource: FolioResource, preview: Bool, password: String,
                 openAs encoding: ArchiveEncoding? = nil) throws -> FolioArchiveInspection {
        guard resource.id.source == source else { throw ArchiveReader.invalid }
        let catalog: Catalog
        let item: Member
        // Different windows and queued operations must keep their own decoded
        // paths. Never share an unlocked header listing with a later open.
        let choice = encoding ?? .automatic
        let originID = resource.id.objectID
        var id = choice == .automatic ? originID : originID + ":" + choice.rawValue
        if !password.isEmpty { id = UUID().uuidString }
        if case .local = resource.address.value {
            let url = try LocalFiles.resolve(resource.archiveSource)
            if let current = catalogs[id], (try? current.verify()) != nil {
                catalog = current
            } else {
                let split = ["zip.001", "7z.001"].contains(resource.archiveSuffix ?? "")
                if split {
                    catalog = try Self.join(url, id: id)
                } else {
                    catalog = Catalog(id: id, url: url, original: [url: try LocalFiles.version(at: url)], depth: 0, used: 0)
                }
                try register(catalog, name: resource.displayName, writable: !split && resource.capabilities.write,
                             encoding: choice, password: password)
            }
            guard let root = catalog.members[""] else { throw ArchiveReader.invalid }
            item = root
        } else if encoding != nil {
            _ = try member(resource.archiveSource)
            catalog = try self.catalog(id, originID: originID, encoding: choice)
            guard let root = catalog.members[""] else { throw ArchiveReader.invalid }
            item = root
        } else {
            (catalog, item) = try member(resource.archiveSource)
        }
        var inspection = FolioArchiveInspection()
        inspection.member = item.file
        inspection.format = catalog.format
        inspection.encoding = catalog.encoding
        inspection.encodingChoice = catalog.choice
        inspection.requiresPassword = item.file.archiveEncrypted == true
        if let ratio = item.file.archiveCompressionRatio { inspection.compressionRatio = ratio }
        if preview {
            inspection.content = try catalog.reader(password: password).read(item.path, limit: 3 << 20)
            try catalog.verify()
        }
        return inspection
    }

    func page(_ query: DirectoryPageQuery) throws -> FolioDirectoryPage {
        guard query.location.source == source else { throw DirectoryFailure(.accessDenied) }
        let address = query.location.address.archiveMember
        let catalog = try catalog(address.archiveID)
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

    func extract(_ input: FolioActionSource, to destination: URL, password: String) throws {
        let (catalog, item) = try member(input)
        let temp = FileTransfer.staging(at: destination)
        let files = FileManager.default
        let directory = item.file.capabilities.list
        let prefix = item.path.isEmpty ? "" : item.path + "/"
        if directory {
            try files.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        var staging = directory ? try FileTransfer.StagingEntry(temp) : nil
        defer { staging?.cleanUp() }
        let reader = try catalog.reader(password: password)
        var found = false
        while let entry = try reader.next() {
            if directory {
                guard entry.path.hasPrefix(prefix) else { continue }
            } else if entry.path != item.path { continue }
            let leaf = directory ? String(entry.path.dropFirst(prefix.count)) : ""
            let target = directory ? temp.appending(path: leaf) : temp
            let parent = entry.directory ? target : target.deletingLastPathComponent()
            if directory {
                try files.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            if !entry.directory {
                let descriptor = open(target.path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_EXCL | O_CLOEXEC, 0o600)
                guard descriptor >= 0 else { throw LocalFiles.error() }
                let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? output.close() }
                if !directory {
                    var entryStage = try FileTransfer.StagingEntry(temp, handle: output)
                    var handedOff = false
                    defer { if !handedOff { entryStage.cleanUp() } }
                    try reader.stream(entry) { try output.write(contentsOf: $0) }
                    try output.synchronize()
                    try entryStage.detach()
                    staging = entryStage
                    handedOff = true
                } else {
                    try reader.stream(entry) { try output.write(contentsOf: $0) }
                    try output.synchronize()
                }
            }
            found = true
        }
        guard directory || found else { throw ArchiveReader.invalid }
        try catalog.verify()
        try FileTransfer.publish(temp, to: destination)
    }

    func editingTarget(_ input: FolioActionSource) throws -> URL {
        let (catalog, entry) = try member(input)
        guard entry.file.capabilities.write, catalog.depth == 0 else { throw ArchiveReader.invalid }
        return catalog.input
    }

    func perform(_ action: FileActionPlan, index: Int, target: URL?, password: String) throws
        -> (url: URL, adjustedNames: Bool) {
        if action.kind == .createArchive {
            guard let target else { throw ArchiveReader.invalid }
            let sources = action.archiveOptions.perDirectory ? [action.sources[index]] : action.sources
            let quick = action.archiveOptions.quickZIP == true
            let destination = target.deletingLastPathComponent()
            if quick {
                for input in sources where input.address.local.kind == .directory {
                    var relation = FileManager.URLRelationship.other
                    try FileManager.default.getRelationship(&relation, ofDirectoryAt: LocalFiles.resolve(input), toItemAt: destination)
                    guard relation == .other else { throw ActionFailure.rejected("不能将文件夹压缩到自身或其子目录。") }
                }
            }
            let temp = FileTransfer.staging(at: target)
            let writer = try ArchiveWriter(temp, options: action.archiveOptions, password: password)
            var stage = try FileTransfer.StagingEntry(temp, handle: writer.stagingHandle)
            defer { stage.cleanUp() }
            for input in sources {
                let url = try LocalFiles.resolve(input)
                guard quick || !target.resolvingSymlinksInPath().path.hasPrefix(url.resolvingSymlinksInPath().path + "/") else {
                    throw ArchiveReader.invalid
                }
                try writer.append(url, path: url.lastPathComponent)
            }
            try writer.closeAndVerify(temp, password: password)
            try stage.detach()
            try writer.closeStaging()
            if quick {
                var number = 1
                while true {
                    let name = WindowsZIPNames.numbered(target.lastPathComponent, number)
                    let output = destination.appending(component: name, directoryHint: .notDirectory)
                    if try FileTransfer.publishIfVacant(temp, to: output) {
                        return (output, writer.adjustedNames)
                    }
                    number += 1
                }
            }
            if action.archiveOptions.volumeBytes > 0 {
                try Self.split(temp, into: target, volumeBytes: action.archiveOptions.volumeBytes)
            } else { try FileTransfer.publish(temp, to: target) }
            return (target, false)
        }

        let (catalog, first) = try member(action.sources[0])
        guard first.file.capabilities.write, catalog.depth == 0, let version = catalog.origins[catalog.input] else {
            throw ArchiveReader.invalid
        }
        var selected = Set<String>()
        for reference in action.sources where !reference.address.archiveMember.member.isEmpty {
            let (origin, item) = try member(reference)
            guard origin === catalog else { throw ArchiveReader.invalid }
            selected.insert(item.path)
        }
        let temp = FileTransfer.staging(at: catalog.input)
        let writer = try ArchiveWriter(temp, options: .init(), password: "")
        var stage = try FileTransfer.StagingEntry(temp, handle: writer.stagingHandle)
        defer { stage.cleanUp() }
        let reader = try catalog.reader()
        while let entry = try reader.next() {
            var path = entry.path
            if selected.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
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
            guard !catalog.input.path.hasPrefix(input.path + "/"), input.path != catalog.input.path else { throw ArchiveReader.invalid }
            try writer.append(input, path: name)
        }
        try writer.closeAndVerify(temp, password: "")
        try stage.detach()
        try writer.closeStaging()
        try FileTransfer.publish(temp, to: catalog.input, replacing: version)
        catalogs[catalog.id] = nil
        return (catalog.input, false)
    }
}
