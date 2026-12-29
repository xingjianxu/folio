import Foundation

/// Capture the actual selected entries and destination. Never reconstruct them
/// from display strings or look up a pane's current selection after suspension.
enum FileAction {
    case createFile(name: String, in: BrowserLocation, content: Data? = nil)
    case createDirectory(name: String, in: BrowserLocation)
    case createFiles(relativePaths: [String], in: BrowserLocation)
    case createDirectories(relativePaths: [String], in: BrowserLocation)
    case rename(BrowserItem, to: String)
    case copy([BrowserItem], to: BrowserLocation)
    case createSymlink([BrowserItem], to: BrowserLocation)
    case transferResult(TransferKind, BrowserResultSelection, to: BrowserLocation)
    case copyTemplate(SavedResource, name: String, in: BrowserLocation)
    case move([BrowserItem], to: BrowserLocation)
    case moveToNewDirectory([BrowserItem], name: String, in: BrowserLocation)
    case trash([BrowserItem])
    case restore([BrowserItem], to: BrowserLocation?)

    func request(in instanceID: String) throws -> FileActionPlan {
        var request = FileActionPlan()
        request.instanceID = instanceID
        request.requestID = UUID().uuidString
        switch self {
        case let .createFile(name, location, content):
            if let content { request.initialContent = content }
            request.kind = .createFile
            request.name = name
            request.destination = try location.actionDestination()
        case let .createDirectory(name, location):
            request.kind = .createDirectory
            request.name = name
            request.destination = try location.actionDestination()
        case let .createFiles(paths, location):
            request.kind = .createFile
            request.relativePaths = paths
            request.destination = try location.actionDestination()
        case let .createDirectories(paths, location):
            request.kind = .createDirectory
            request.relativePaths = paths
            request.destination = try location.actionDestination()
        case let .rename(item, name):
            request.kind = .rename
            request.name = name
            request.sources = try [item.actionSource()]
        case let .copy(items, location):
            request.kind = .copy
            request.sources = try items.map { try $0.actionSource() }
            request.destination = try location.actionDestination()
        case let .createSymlink(items, location):
            request.kind = .createSymlink
            request.sources = try items.map { try $0.actionSource() }
            request.destination = try location.actionDestination()
        case let .transferResult(kind, selection, location):
            switch kind {
            case .copy: request.kind = .copy
            case .move: request.kind = .move
            case .createSymlink: throw ActionFailure.rejected("请明确选择要创建符号链接的原件。")
            }
            request.resultSelection = selection.request
            request.destination = try location.actionDestination()
        case let .copyTemplate(source, name, location):
            request.kind = .copy
            request.sources = [source.reference]
            request.name = name
            request.destination = try location.actionDestination()
        case let .move(items, location):
            request.kind = .move
            request.sources = try items.map { try $0.actionSource() }
            request.destination = try location.actionDestination()
        case let .moveToNewDirectory(items, name, location):
            request.kind = .moveToNewDirectory
            request.sources = try items.map { try $0.actionSource() }
            request.name = name
            request.destination = try location.actionDestination()
        case let .restore(items, destination):
            request.kind = .restore
            request.sources = try items.map { try $0.actionSource() }
            if let destination { request.destination = try destination.actionDestination() }
        case let .trash(items):
            guard items.allSatisfy(\.canMoveToTrash) else {
                throw ActionFailure.rejected("所选项目无法全部移入废纸篓。")
            }
            request.kind = .trash
            request.sources = try items.map { try $0.actionSource() }
        }
        try request.validateIntent()
        return request
    }
}

extension BrowserItem {
    var canMoveToTrash: Bool {
        guard let capabilities = resource?.capabilities else { return false }
        return capabilities.delete && capabilities.restore
    }

    func actionSource() throws -> FolioActionSource {
        guard let resource else { throw ActionFailure.rejected("请选择可操作的文件或文件夹。") }
        var source = FolioActionSource()
        source.id = resource.id
        source.address = resource.address
        return source
    }
}

private extension BrowserLocation {
    func actionDestination() throws -> FolioLocation {
        guard let fileLocation else { throw ActionFailure.rejected("请选择有效的目标文件夹。") }
        return fileLocation
    }
}

extension FileActionPlan {
    func validateIntent() throws {
        do {
            try validate()
        } catch InvalidAction.name {
            throw ActionFailure.rejected("请输入有效的单个文件或文件夹名称。")
        } catch InvalidAction.instance {
            throw ActionFailure.rejected("来源和目标必须属于当前数据目录。")
        } catch {
            throw ActionFailure.rejected("请检查所选项目和目标位置。")
        }
    }
}

/// Identify an accepted job across view changes without retaining a deletion confirmation.
struct ActionRequestID: Equatable, Sendable {
    let instanceID: String
    let requestID: String
    let kind: FolioActionKind

    init(instanceID: String, requestID: String, kind: FolioActionKind) {
        self.instanceID = instanceID
        self.requestID = requestID
        self.kind = kind
    }

    init(_ request: FileActionPlan) {
        instanceID = request.instanceID
        requestID = request.requestID
        kind = request.kind
    }

    init(_ summary: FolioJobSummary) {
        instanceID = summary.instanceID
        requestID = summary.requestID
        kind = summary.kind
    }
}

enum ActionFailure: LocalizedError {
    case rejected(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case let .rejected(reason): reason
        case .invalidResponse: "任务信息无效。"
        }
    }
}

extension FolioJobSnapshot {
    var itemFailures: [FolioJobItemResult] { items.filter(\.didFail) }
    var conflicts: [FolioJobItemResult] { items.filter(\.hasConflict) }
    var isTracking: Bool { summary.tracksUpdates }
}

extension FolioJobSummary {
    var tracksUpdates: Bool { [.queued, .running, .waiting, .paused].contains(state) }
}
