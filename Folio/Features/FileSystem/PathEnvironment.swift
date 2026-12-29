import Foundation

extension FolioContext {
    var pathEnvironment: PathEnvironment? {
        return PathEnvironment(source: initialLocation.source, home: URL.homeDirectory.path)
    }
}

struct PathEnvironment {
    let source: FolioSourceKey
    let home: String

    /// Expand a leading directory token only. Never interpolate arbitrary
    /// environment values or interpret punctuation inside a file name.
    func expand(_ text: String, from current: BrowserLocation) -> Data? {
        guard let location = current.fileLocation, location.source == source,
              source.sourceID == "local", !source.instanceID.isEmpty else { return nil }
        let token = text.prefix { $0 != "/" }
        var path: Data
        switch token {
        case "~", "$HOME", "${HOME}": path = Data(home.utf8)
        case "$PWD", "${PWD}": path = location.address.local.path
        default: return nil
        }
        let suffix = text.dropFirst(token.count)
        if path.last == 0x2F, !suffix.isEmpty { path.removeLast() }
        path.append(contentsOf: suffix.utf8)
        return path
    }
}
