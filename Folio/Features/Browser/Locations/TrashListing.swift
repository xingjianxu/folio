import Foundation

/// Device keys and addresses stay in their native byte form. Only labels are lossy.
struct TrashListing {
    let source: FolioSourceKey
    private(set) var volumes: [FolioTrashVolume] = []
    private var seen: Set<FolioResourceID> = []

    mutating func append(_ batch: FolioTrashVolume) throws {
        guard !batch.deviceID.isEmpty, !batch.displayName.isEmpty else { throw InvalidBrowse.identity }
        for entry in batch.entries {
            try entry.resource.validate()
            guard entry.resource.id.source == source, case .local = entry.resource.address.value,
                  seen.insert(entry.resource.id).inserted else { throw InvalidBrowse.identity }
            if entry.hasOriginal {
                try entry.original.validate()
                guard entry.original.source == source, case .local = entry.original.address.value,
                      entry.original.address.local.kind == entry.resource.address.local.kind else {
                    throw InvalidBrowse.address
                }
            }
        }
        if let index = volumes.firstIndex(where: { $0.deviceID == batch.deviceID }) {
            guard volumes[index].displayName == batch.displayName,
                  volumes[index].error == batch.error else { throw InvalidBrowse.identity }
            volumes[index].entries.append(contentsOf: batch.entries)
        } else {
            volumes.append(batch)
        }
    }

    func filtered(by device: Data?) -> [FolioTrashVolume] {
        guard let device else { return volumes }
        return volumes.filter { $0.deviceID == device }
    }
}

extension FolioTrashVolume {
    var deviceName: String { displayName == "/" ? "启动磁盘" : displayName }

    var limitation: String? {
        guard hasError else { return nil }
        switch error {
        case .unsupported: return "此设备不支持废纸篓，删除项目将永久移除。"
        case .accessDenied: return "Folio 无权读取此设备的废纸篓。"
        case .stale: return "废纸篓位置已更改，请刷新。"
        default: return "无法完整读取此设备的废纸篓，请刷新。"
        }
    }
}

extension FolioTrashEntry {
    var originalPath: String? {
        hasOriginal ? String(decoding: original.address.local.path, as: UTF8.self) : nil
    }
    var deletedAt: Date? {
        hasDeletedUnixMillis ? Date(timeIntervalSince1970: Double(deletedUnixMillis) / 1000) : nil
    }
}

extension LocalDirectorySource {
    func listTrash(for source: FolioSourceKey) async throws -> TrashListing {
        try source.validate()
        guard context.source == source else { throw DirectoryFailure(.stale) }
        return try await actions.trash()
    }
}
