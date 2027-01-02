import Foundation

extension FolioResource {
    var archiveSource: FolioActionSource {
        var source = FolioActionSource()
        source.id = id
        source.address = address
        return source
    }

    static let archiveSuffixes = ["tar.gz", "tar.bz2", "tar.xz", "tar.zst", "zip.001", "7z.001", "zip", "tar",
                                  "tgz", "tbz2", "txz", "tzst", "7z", "rar", "iso"]

    var archiveSuffix: String? {
        Self.archiveSuffixes.first { displayName.lowercased().hasSuffix("." + $0) }
    }

    var extractionName: String {
        let base = String(displayName.dropLast(archiveSuffix.map { $0.count + 1 } ?? 0))
        return ["", ".", "..", displayName].contains(base) ? displayName + " 解压" : base
    }
}

struct ArchiveSettings {
    var name = ""
    var level = 6
    var perDirectory = false
    var volumeKiB = 0
    var encrypt = false
    var smart = true
    var format: ArchiveFormat = .zip
    var method: String?
    var hideNames = false
    var quickZIP = false

    mutating func select(_ newFormat: ArchiveFormat) {
        guard newFormat != format else { return }
        if name.lowercased().hasSuffix("." + format.rawValue) {
            name.removeLast(format.rawValue.count + 1)
        }
        format = newFormat
        name = outputName
        method = nil
        hideNames = false
        if !format.supportsEncryption {
            encrypt = false
            volumeKiB = 0
        }
        if !format.supportsEncryption && level == 0 { level = 6 }
    }

    var outputName: String {
        let suffix = "." + format.rawValue
        return name.isEmpty || name.lowercased().hasSuffix(suffix) ? name : name + suffix
    }
}

/// An archive action never reads the current selection after opening its sheet.
/// Whole-archive extraction always uses the unfiltered top level.
enum ArchiveOperation {
    case create([BrowserItem])
    case shelf(SavedShelf)
    case extract([FolioResource], root: FolioResource?)
    case add(FolioResource, TransferSources)
    case rename(FolioResource)
    case remove([FolioResource])
    case preview(FolioResource)

    var title: String {
        switch self {
        case .create, .shelf: "创建压缩包"
        case .extract(let members, let root): root == nil ? "提取所选 \(members.count) 项" : "解压全部"
        case .add: "添加到压缩包"
        case .rename: "重命名成员"
        case .remove(let members): "移除 \(members.count) 项"
        case .preview: "预览"
        }
    }

    var creates: Bool {
        switch self { case .create, .shelf: true; default: false }
    }

    var needsTarget: Bool {
        if case .extract = self { return true }
        return creates
    }

    var defaults: ArchiveSettings {
        var settings = ArchiveSettings()
        switch self {
        case .create(let items):
            settings.name = items.count == 1 ? items[0].fileName + ".zip" : "Archive.zip"
        case .shelf(let shelf): settings.name = shelf.name + ".zip"
        case .rename(let member): settings.name = member.displayName
        case .extract(_, let root?): settings.name = root.extractionName
        default: break
        }
        return settings
    }

    func groups(_ settings: ArchiveSettings) -> Bool {
        guard case .extract(let members, .some) = self else { return false }
        return settings.smart && !(members.count == 1 && members[0].capabilities.list)
    }
}

@MainActor
struct ArchivePlan: Identifiable {
    let id = UUID()
    let operation: ArchiveOperation
    let browser: BrowserState
    let localFiles: LocalDirectorySource
    let origin: FolioResource
    private let virtualOrigin: BrowserLocation?
    let layout: PaneLayout?
    let target: BrowserState?
    let fixed: FolioResource?
    let shelf: ShelfSession?
    let session: ArchiveSession?

    init(_ operation: ArchiveOperation, browser: BrowserState, layout: PaneLayout? = nil,
         shelf: ShelfSession? = nil, drop: FolioResource? = nil) throws {
        // Collections and recent files have real rows but no enclosing directory.
        // A fixed creation destination supplies the local context in those views.
        guard let localFiles = browser.localFiles, let directory = browser.directory,
              let origin = directory.resource ?? (operation.creates ? drop : nil),
              localFiles.context.source == origin.id.source else { throw DirectoryFailure(.stale) }
        virtualOrigin = directory.resource == nil ? directory.location : nil
        self.operation = operation
        self.browser = browser
        self.localFiles = localFiles
        self.origin = origin
        self.layout = layout
        self.shelf = shelf
        session = browser.archive
        target = operation.needsTarget ? layout?.targetPane?.browser : nil
        fixed = drop ?? target?.directory?.resource
        try validate()
    }

    private func validate() throws {
        let sameLocation = virtualOrigin.map { browser.currentLocation == $0 && browser.directory?.resource == nil }
            ?? (browser.directory?.resource?.id == origin.id)
        guard localFiles.context.source == origin.id.source, sameLocation, browser.archive === session else {
            throw DirectoryFailure(.stale)
        }
        if case .shelf(let saved) = operation {
            guard let current = shelf?.current, current.id == saved.id,
                  current.entries.elementsEqual(saved.entries, by: { $0.id == $1.id && $0.source == $1.source })
            else { throw ActionFailure.rejected("暂存区内容已更改，请重新确认。") }
        }
        guard operation.needsTarget, let layout else { return }
        if let problem = layout.lockedTargetProblem { throw ActionFailure.rejected(problem) }
        guard layout.activePane.browser === browser, layout.targetPane?.browser === target, target?.archive == nil,
              target == nil || fixed != nil else { throw ActionFailure.rejected("请重新选择本机目标栏。") }
    }

    func submit(_ settings: ArchiveSettings, destination: FolioResource?, password: String = "") async throws -> FolioJobSnapshot {
        try validate()
        var request = FileActionPlan()
        request.instanceID = origin.id.source.instanceID
        request.requestID = UUID().uuidString
        switch operation {
        case .create, .shelf:
            let items: [BrowserItem]
            if case .shelf(let saved) = operation {
                let files = TransferSources(sources: saved.entries.map { .reference($0.source, shelfItemName: $0.name) })
                items = try await files.resolve(in: origin.id.source, page: localFiles.page).items
            } else if case .create(let selection) = operation {
                items = selection
            } else { throw DirectoryFailure(.invalidRequest) }
            request.kind = .createArchive
            request.sources = try items.map { try $0.actionSource() }
            request.archiveOptions.format = settings.format
            request.archiveOptions.method = settings.method
            request.archiveOptions.hideNames = settings.hideNames
            if settings.quickZIP { request.archiveOptions.quickZIP = true }
            if settings.encrypt && settings.format == .zip &&
                (password.utf8.count > 99 || !password.utf8.allSatisfy({ (32...126).contains($0) })) {
                throw ActionFailure.rejected("ZIP 密码请使用 99 个以内的可打印 ASCII 字符。中文密码可使用 7z 格式。")
            }
            request.archiveOptions.level = UInt32(clamping: settings.level)
            request.archiveOptions.perDirectory = settings.perDirectory
            request.archiveOptions.encrypted = settings.encrypt
            guard (0...1_073_741_824).contains(settings.volumeKiB),
                  settings.volumeKiB == 0 || settings.volumeKiB >= 64,
                  !settings.encrypt || !password.isEmpty else {
                throw ActionFailure.rejected("请检查密码和分卷大小。分卷至少为 64 KiB。")
            }
            request.archiveOptions.volumeBytes = UInt64(settings.volumeKiB) * 1024
            if !settings.perDirectory { request.name = settings.outputName }
        case .extract(let members, let root):
            request.kind = .copy
            if let root, operation.groups(settings) {
                request.sources = [root.archiveSource]
                request.name = settings.name
            } else {
                request.sources = members.map(\.archiveSource)
            }
        case .add(let directory, let files):
            guard directory.capabilities.write, files.sources.count == 1 else {
                throw ActionFailure.rejected("每次可添加一个文件或整个文件夹。")
            }
            let batch = try await files.resolve(in: origin.id.source, page: localFiles.page)
            request.kind = .addToArchive
            request.sources = [directory.archiveSource, try batch.items[0].actionSource()]
        case .rename(let member):
            guard member.capabilities.write else { throw DirectoryFailure(.accessDenied) }
            request.kind = .renameArchiveMember
            request.sources = [member.archiveSource]
            request.name = settings.name
        case .remove(let members):
            guard members.allSatisfy(\.capabilities.write) else { throw DirectoryFailure(.accessDenied) }
            request.kind = .removeFromArchive
            request.sources = members.map(\.archiveSource)
        case .preview: throw DirectoryFailure(.unsupported)
        }
        if operation.needsTarget {
            guard let destination, destination.id.source == origin.id.source, destination.address.local.kind == .directory,
                  let targetLocation = destination.transferLocation.fileLocation else {
                throw ActionFailure.rejected("请选择当前资料库的本机目标文件夹。")
            }
            if let fixed, fixed.id != destination.id || fixed.address != destination.address {
                throw ActionFailure.rejected("目标已更改，请重新选择。")
            }
            let query = DirectoryQuery(location: destination.transferLocation, ascending: true, text: "", locate: false)
            let page = try await localFiles.page(for: query.request(at: targetLocation, offset: 0, limit: 1))
            guard page.directory.id == destination.id, page.directory.address == destination.address,
                  page.directory.capabilities.write else { throw DirectoryFailure(.stale) }
            if let problem = PaneTransfer.targetProblem(target, expected: fixed, destination: destination) {
                throw ActionFailure.rejected(problem)
            }
            request.destination = targetLocation
        }
        try validate()
        return try await localFiles.actions.archive(request, password: password)
    }

    func follow(_ job: FolioJobSnapshot, destination: FolioResource?) async throws {
        let result = try await localFiles.actions.watch(job.summary)
        guard result.summary.state == .succeeded, let first = result.items.first(where: { $0.hasOutput }) else {
            throw ActionFailure.rejected("任务\(result.stateDescription)，请在任务面板查看详情。")
        }
        if let destination {
            let pane = target ?? browser
            guard pane.directory?.resource?.id == (target == nil ? origin.id : destination.id),
                  pane.archive === (target == nil ? session : nil) else { return }
            if target == nil { browser.archive = nil }
            pane.locateArchiveOutput(first.output, in: destination)
        } else if let session, browser.archive === session {
            try await session.open(first.output, encoding: session.path.first?.root.encodingChoice ?? .automatic)
            browser.reveal(first.output, in: origin.transferLocation)
        }
    }
}
