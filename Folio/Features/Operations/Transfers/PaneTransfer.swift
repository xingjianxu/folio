import Foundation

enum TransferKind {
    case copy, move, createSymlink

    var title: String {
        switch self {
        case .copy: "复制"
        case .move: "移动"
        case .createSymlink: "创建符号链接"
        }
    }

    var symbol: String {
        switch self {
        case .copy: "doc.on.doc"
        case .move: "folder"
        case .createSymlink: "link"
        }
    }

    func action(_ items: [BrowserItem], to destination: BrowserLocation, verify: Bool = false) -> FileAction {
        switch self {
        case .copy: .copy(items, to: destination, verify: verify)
        case .move: .move(items, to: destination, verify: verify)
        case .createSymlink: .createSymlink(items, to: destination)
        }
    }

    func actionTitle(in layout: PaneLayout?) -> String {
        if self == .createSymlink {
            if layout?.lockedTargetProblem != nil { return title + "（请重新选择目标）" }
            guard let path = layout?.direction.targetPath else { return title }
            return "在目标创建符号链接  " + path
        }
        guard let layout else { return title + "到" }
        if layout.lockedTargetProblem != nil { return title + "到目标（请重新选择）" }
        guard let path = layout.direction.targetPath else { return title + "到" }
        let showPath = layout.lockedTargetID != nil || layout.panes.count > 2
        return title + "到目标" + (showPath ? "  " + path : "")
    }
}

extension FolioResource {
    var transferLocation: BrowserLocation {
        var location = FolioLocation()
        location.source = id.source
        location.address = address
        return BrowserLocation(location)
    }
}

/// A selection is fixed when the sheet opens. Only a single-pane picker may
/// change its destination. Keep the identity as well as the actual path bytes.
struct TransferSelection {
    let origin: FolioResource
    let items: [BrowserItem]
    var result: BrowserResultSelection? = nil
    var batch: FileOperationBatch? = nil
    var origins: [FolioResource] {
        if let parents = batch?.origins, !parents.isEmpty { return parents }
        return [origin]
    }

    static func capture(in browser: BrowserState, origin: FolioResource, items: [BrowserItem]? = nil,
                        recursive: Bool = true) -> TransferSelection {
        let raw = items ?? browser.selectedItems
        let batch = browser.outlineActive ? FileOperationBatch(raw, in: browser) : nil
        return TransferSelection(origin: origin, items: recursive ? batch?.roots ?? raw : raw,
                                 result: items == nil ? browser.resultSelection : nil, batch: batch)
    }

    var count: Int { result?.count ?? items.count }

    // A new-folder sheet freezes its file list even if keyboard focus changes.
    // Every captured item must still belong to the current filtered result.
    func isVisible(in browser: BrowserState) -> Bool {
        guard browser.selectionIsCurrent else { return false }
        if let batch { return batch.matches(browser) }
        if let result { return result.matches(browser.directory) }
        var remaining = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        for item in browser.visibleItems where remaining[item.id]?.resource == item.resource {
            remaining.removeValue(forKey: item.id)
        }
        for item in browser.selectedRows.values where remaining[item.id]?.resource == item.resource {
            remaining.removeValue(forKey: item.id)
        }
        return remaining.isEmpty
    }

    var description: String {
        if let result {
            return result.excluded.isEmpty ? "当前结果中的全部项目" : "已排除 \(result.excluded.count) 项"
        }
        return items.prefix(2).map(\.name).joined(separator: "、") + (count > 2 ? "…" : "")
    }

    static func destinationProblem(from origin: FolioResource, to destination: FolioResource) -> String? {
        guard destination.id.source.instanceID.utf8.elementsEqual(origin.id.source.instanceID.utf8) else {
            return "无法在不同数据目录之间传输文件，请重新选择目标。"
        }
        guard destination.browserKind == .directory, destination.capabilities.write else {
            return "目标文件夹不可写，请重新选择。"
        }
        guard destination.id != origin.id, destination.transferLocation != origin.transferLocation else {
            return "请选择与源不同的目标文件夹。"
        }
        return nil
    }

    func problem(_ kind: TransferKind, destination: FolioResource?) -> String? {
        if let destination {
            for parent in origins {
                if let issue = Self.destinationProblem(from: parent, to: destination) { return issue }
            }
        }

        if kind == .createSymlink {
            guard origin.id.source.sourceID == "local", origin.address.local.kind == .directory else {
                return "只能从本机文件夹创建符号链接。"
            }
            if let destination, destination.id.source != origin.id.source || !destination.capabilities.createSymlink {
                return "目标文件夹不支持符号链接，请重新选择。"
            }
            if result != nil { return "请明确选择要创建符号链接的原件。" }
        }
        if let result {
            guard items.isEmpty, result.directoryID == origin.id, count > 0 else {
                return "选区已失效，请刷新后重新选择。"
            }
            // Only the scheduler can verify the capabilities of every member.
            return nil
        }
        guard !items.isEmpty else { return "请先选择要传输的项目。" }
        for item in items {
            guard let resource = item.resource, resource.id.source == origin.id.source,
                  resource.capabilities.read, resource.address.local.kind != .directory || resource.capabilities.list else {
                return "所选项目无法全部读取。"
            }
            if kind == .createSymlink, ![.file, .directory].contains(resource.address.local.kind) {
                return "只能为本机文件或文件夹创建符号链接。"
            }
            if kind == .move && !resource.capabilities.delete {
                return "没有权限移除所选的源项目。"
            }
            if let destination, resource.address.local.kind == .directory, destination.id.source == resource.id.source {
                let path = resource.address.local.path
                if destination.id == resource.id || destination.address.local.path.starts(with: path + [0x2F]) {
                    return "不能将文件夹传输到自身或其子文件夹。"
                }
            }
        }
        return nil
    }
}

@MainActor
struct PaneTransfer: Identifiable {
    let id = UUID()
    let kind: TransferKind
    let source: BrowserState
    let target: BrowserState?
    private let layout: PaneLayout?
    let selection: TransferSelection
    let fixedDestination: FolioResource?

    static func unavailable(_ browser: BrowserState) -> Bool {
        browser.archive != nil || browser.requestID != nil || browser.errorMessage != nil || browser.failedLocation != nil
            || browser.localFiles == nil || browser.directory?.resource == nil
            || browser.localFiles?.context.source.instanceID
                != browser.currentLocation?.fileLocation?.source.instanceID
    }

    static func problem(_ kind: TransferKind, source: BrowserState, target: BrowserState?,
                        layout: PaneLayout? = nil, items: [BrowserItem]? = nil) -> String? {
        if let layout {
            guard layout.activePane.browser === source, layout.targetPane?.browser === target else {
                return "源或目标栏已更改，请重新选择。"
            }
            if let issue = layout.lockedTargetProblem { return issue }
        }
        guard !unavailable(source), let origin = source.directory?.resource else {
            return "源文件夹不可用，请重新加载。"
        }
        if kind == .createSymlink, source.flatOptions != nil || target?.flatOptions != nil {
            return "请先返回实际文件夹，再创建符号链接。"
        }
        if let target, unavailable(target) {
            return "目标文件夹不可用，请重新选择。"
        }
        guard source.selectionIsCurrent else { return FileOperationBatch.stale }
        let selection = TransferSelection.capture(in: source, origin: origin, items: items,
                                                  recursive: kind != .createSymlink)
        return selection.problem(kind, destination: target?.directory?.resource)
    }

    init?(_ kind: TransferKind, source: BrowserState, target: BrowserState?, layout: PaneLayout? = nil) {
        guard Self.problem(kind, source: source, target: target, layout: layout) == nil,
              let origin = source.directory?.resource else { return nil }
        self.layout = layout
        self.kind = kind
        self.source = source
        self.target = target
        selection = TransferSelection.capture(in: source, origin: origin, recursive: kind != .createSymlink)
        fixedDestination = target?.directory?.resource
    }

    static func targetProblem(_ target: BrowserState?, expected fixedDestination: FolioResource?,
                              destination: FolioResource) -> String? {
        if let target {
            guard fixedDestination?.id == destination.id, fixedDestination?.address == destination.address,
                  !Self.unavailable(target), target.directory?.resource?.id == destination.id,
                  target.currentLocation == destination.transferLocation,
                  target.directory?.resource?.capabilities.write == true else {
                return "目标已更改或不可用，请重新选择。"
            }
        }
        return nil
    }

    func problem(destination: FolioResource?) -> String? {
        if let layout, layout.activePane.browser !== source || layout.targetPane?.browser !== target
            || layout.lockedTargetProblem != nil {
            return "源或目标栏已更改，请重新选择。"
        }
        if kind == .createSymlink {
            if source.flatOptions != nil || target?.flatOptions != nil {
                return "请先返回实际文件夹，再创建符号链接。"
            }
            if let target, target.directory?.resource?.capabilities.createSymlink != true {
                return "目标文件夹不支持符号链接，请重新选择。"
            }
        }
        if selection.result != source.resultSelection {
            return "目录结果或选区已更改，请刷新后重新选择。"
        }
        guard !Self.unavailable(source), source.directory?.resource?.id == selection.origin.id,
              source.currentLocation == selection.origin.transferLocation,
              source.selectionIsCurrent,
              source.selectedItems.elementsEqual(selection.batch?.selected ?? selection.items, by: {
                  $0.resource?.id == $1.resource?.id && $0.resource?.address == $1.resource?.address
              }) else { return "源位置或选区已更改，请刷新后重新选择。" }
        guard let destination else { return "请选择目标文件夹。" }
        if let reason = Self.targetProblem(target, expected: fixedDestination, destination: destination) {
            return reason
        }
        if let batch = selection.batch {
            guard batch.matches(source) else { return FileOperationBatch.stale }
            return selection.problem(kind, destination: destination)
        }
        return TransferSelection(origin: selection.origin, items: source.selectedItems, result: source.resultSelection)
            .problem(kind, destination: destination)
    }

    func submit(to destination: FolioResource, timing: TransferTiming = .deferred) async throws {
        if let reason = problem(destination: destination) { throw ActionFailure.rejected(reason) }
        guard let localFiles = source.localFiles,
              let location = destination.transferLocation.fileLocation else { throw DirectoryFailure(.stale) }

        try await selection.batch?.validate(in: source)

        // The target pane may have been hidden in a narrow window, or the
        // directory may have been replaced since the picker displayed it.
        let query = DirectoryQuery(location: destination.transferLocation, ascending: true, text: "", locate: false)
        let current = try await localFiles.page(for: query.request(at: location, offset: 0, limit: 1)).directory
        guard current.id == destination.id, current.address == destination.address else {
            throw ActionFailure.rejected("目标文件夹已更改，请重新选择。")
        }
        let action: FileAction
        if let result = selection.result {
            action = .transferResult(kind, result, to: destination.transferLocation)
        } else {
            action = kind.action(selection.items, to: destination.transferLocation)
        }
        _ = try await localFiles.actions.submit(action, timing: timing) {
            if let reason = problem(destination: current) { throw ActionFailure.rejected(reason) }
        }
    }
}
