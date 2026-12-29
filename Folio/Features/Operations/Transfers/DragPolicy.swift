import Darwin
import Foundation

/// A preview for a directory drop. Re-evaluate with fresh directory entries
/// when dropping, before submitting the chosen operation through FileAction.
enum DragPolicy {
    enum Decision: Equatable {
        case perform(TransferKind)
        case ask([TransferKind])
        case reject(String)
    }

    enum Button { case primary, secondary }

    struct Modifiers: OptionSet {
        let rawValue: Int
        static let option = Self(rawValue: 1)
        static let command = Self(rawValue: 2)
    }

    /// Pass the verified local context's instance ID. Check the entire drag
    /// before probing any local path, including when a modifier forces a copy.
    static func resolve(
        _ selection: TransferSelection,
        to destination: FolioResource?,
        in instanceID: String,
        button: Button = .primary,
        modifiers: Modifiers = [],
        volume: (FolioResource) -> dev_t? = localVolume
    ) -> Decision {
        guard let destination, (try? destination.validate()) != nil else {
            return .reject("无法确认目标文件夹。")
        }
        let origin = selection.origin
        guard (try? origin.validate()) != nil, origin.address.local.kind == .directory else {
            return .reject("无法确认源文件夹。")
        }
        let sources = selection.items.compactMap(\.resource)
        guard sources.count == selection.items.count,
              sources.allSatisfy({ (try? $0.validate()) != nil }) else {
            return .reject("无法确认拖入的项目。")
        }
        guard origin.id.source.instanceID.utf8.elementsEqual(instanceID.utf8),
              destination.id.source.instanceID.utf8.elementsEqual(instanceID.utf8),
              sources.allSatisfy({ $0.id.source.instanceID.utf8.elementsEqual(instanceID.utf8) }) else {
            return .reject("无法在不同数据目录之间传输文件。")
        }
        if let problem = selection.problem(.copy, destination: destination) {
            return .reject(problem)
        }

        guard let targetVolume = volume(destination) else {
            return .reject("无法确认目标文件夹所在的卷。")
        }
        var sameVolume = true
        for source in sources {
            guard let sourceVolume = volume(source) else {
                return .reject("无法确认源项目所在的卷。")
            }
            if sourceVolume != targetVolume { sameVolume = false }
        }

        let moveProblem = origin.capabilities.write
            ? selection.problem(.move, destination: destination)
            : "源文件夹不可写。"
        if button == .secondary || modifiers.contains([.option, .command]) {
            return .ask(moveProblem == nil ? [.copy, .move] : [.copy])
        }
        if modifiers.contains(.command) {
            if let moveProblem { return .reject(moveProblem) }
            return .perform(.move)
        }
        if modifiers.contains(.option) || !sameVolume || moveProblem != nil {
            return .perform(.copy)
        }
        return .perform(.move)
    }

    /// Use the entry's device, never its link target, display name or opaque ID.
    private static func localVolume(_ resource: FolioResource) -> dev_t? {
        guard resource.id.source.sourceID == "local",
              case let .local(address) = resource.address.value else { return nil }
        let path = address.path.map { CChar(bitPattern: $0) } + [0]
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        switch (address.kind, info.st_mode & S_IFMT) {
        case (.file, S_IFREG), (.directory, S_IFDIR), (.symlink, S_IFLNK): return info.st_dev
        default: return nil
        }
    }
}
