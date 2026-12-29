import Foundation

extension FolioEventCursor {
    func validate() throws {
        guard streamID.count == 16, hasSequence else { throw InvalidBrowse.eventCursor }
    }
}

extension FolioSourceKey {
    func matches(_ other: Self) -> Bool {
        instanceID.utf8.elementsEqual(other.instanceID.utf8)
            && sourceID.utf8.elementsEqual(other.sourceID.utf8)
    }
}

extension FolioLocation {
    func directoryComponents() throws -> [Data] {
        try validate()
        guard case let .local(local) = address.value, local.kind == .directory
        else { throw InvalidBrowse.address }
        let parts = local.path.split(separator: 0x2F)
        guard !parts.contains(Data("..".utf8)) else { throw InvalidBrowse.address }
        return parts.filter { $0 != Data(".".utf8) }
    }
}
