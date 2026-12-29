import Foundation

struct FlatOptions: Equatable {
    enum Mode: String, CaseIterable {
        case files = "仅文件"
        case grouped = "按目录分组"
        case mixed = "目录与文件"
        case empty = "仅空目录"
    }

    var mode: Mode = .files
    var depth = ""
    var excluded = ""
    var extensions = ""
    var excludeHidden = true

    private func terms(_ input: String) -> [String] {
        input.split { ",，\n".contains($0) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func request(at location: FolioLocation) throws -> FlatDirectoryQuery {
        var request = FlatDirectoryQuery()
        request.location = location
        switch mode {
        case .files, .grouped: request.mode = .files
        case .mixed: request.mode = .filesAndDirectories
        case .empty: request.mode = .emptyDirectories
        }
        let value = depth.trimmingCharacters(in: .whitespaces)
        if !value.isEmpty {
            guard let limit = UInt32(value), limit > 0 else {
                throw DirectoryFailure("深度应为正整数，留空表示不限。")
            }
            request.maxDepth = limit
        }
        request.excludeHidden = excludeHidden
        request.excludedDirectories = terms(excluded).map { Data($0.utf8) }
        if mode != .empty {
            request.fileExtensions = terms(extensions).map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
        }
        do { try request.validate() }
        catch { throw DirectoryFailure("请填写相对目录或目录名，文件类型只填最后一段扩展名。") }
        return request
    }
}

/// Keep the native parent address, even for a path that cannot round-trip through UTF-8.
struct FlatOrigin {
    let path: Data
    let label: String
    var beginsGroup = false

    init(_ resource: FolioResource) throws {
        let address = resource.address.local.path
        guard let slash = address.lastIndex(of: 0x2F) else { throw DirectoryFailure(.stale) }
        path = slash == address.startIndex ? Data([0x2F]) : Data(address[..<slash])
        label = String(decoding: path, as: UTF8.self)
    }
}

extension BrowserDirectory {
    mutating func sortFlat(grouped: Bool, ascending: Bool) {
        items.sort { lhs, rhs in
            guard let a = lhs.flatOrigin, let b = rhs.flatOrigin else { return lhs.id < rhs.id }
            if grouped && a.path != b.path {
                let order = a.label.localizedStandardCompare(b.label)
                return order == .orderedSame ? a.path.lexicographicallyPrecedes(b.path) : order == .orderedAscending
            }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame { return order == (ascending ? .orderedAscending : .orderedDescending) }
            return a.path == b.path ? lhs.id < rhs.id : a.path.lexicographicallyPrecedes(b.path)
        }
        var previous: Data?
        for index in items.indices {
            let parent = items[index].flatOrigin?.path
            items[index].flatOrigin?.beginsGroup = grouped && parent != previous
            previous = parent
        }
    }
}
