import Foundation

extension SampleDirectorySource.Place {
    var displayName: String {
        guard let path = location.fileLocation?.address.local.path else { return name }
        return LocalFiles.directoryDisplayName(name, at: String(decoding: path, as: UTF8.self))
    }
}

struct BreadcrumbPath {
    typealias Place = SampleDirectorySource.Place

    let components: [Place]

    init(location: BrowserLocation) {
        var path: [Place] = []
        if let bytes = location.fileLocation?.address.local.path {
            var prefix = Data("/".utf8)
            if let root = location.replacingPath(prefix) {
                path.append(Place(location: root, name: "/", parent: nil))
            }
            for part in bytes.split(separator: 0x2F) {
                if prefix.count > 1 { prefix.append(0x2F) }
                prefix.append(contentsOf: part)
                if let target = location.replacingPath(prefix) {
                    path.append(Place(
                        location: target, name: String(decoding: part, as: UTF8.self),
                        parent: path.last?.location
                    ))
                }
            }
            components = path
            return
        }
        var next: BrowserLocation? = location
        while let id = next, let place = SampleDirectorySource.places.first(where: { $0.location == id }) {
            path.append(place)
            next = place.parent
        }
        components = path.reversed()
    }

    var text: String {
        if let path = components.last?.location.fileLocation?.address.local.path {
            return String(decoding: path, as: UTF8.self)
        }
        return "/" + components.map(\.name).joined(separator: "/")
    }

    var siblings: [Place] {
        guard let current = components.last, current.location.fileLocation == nil else { return [] }
        return SampleDirectorySource.places.filter {
            $0.parent == current.parent && $0.location != current.location
        }
    }

    static func resolve(_ text: String, from current: BrowserLocation? = nil,
                        environment: PathEnvironment? = nil, completed: BrowserLocation? = nil) -> BrowserLocation? {
        if let current, let path = current.fileLocation?.address.local.path {
            if !text.hasPrefix("/") {
                guard let expanded = environment?.expand(text, from: current) else { return nil }
                return current.replacingPath(expanded)
            }
            // A display name can contain bytes that do not round-trip
            // through the field's UTF-8 display string. Keep the original prefix.
            let anchor = completed?.fileLocation?.source == current.fileLocation?.source ? completed : nil
            let bytes = anchor?.fileLocation?.address.local.path ?? path
            let prefix = String(decoding: bytes, as: UTF8.self)
            if text.utf8.starts(with: prefix.utf8) {
                let suffix = text.utf8.dropFirst(prefix.utf8.count)
                if suffix.isEmpty || suffix.first == 0x2F {
                    return current.replacingPath(bytes + Data(suffix))
                }
            }
            return current.replacingPath(Data(text.utf8))
        }
        var parent: BrowserLocation?
        for name in text.split(separator: "/") {
            guard let place = SampleDirectorySource.places.first(where: {
                $0.parent == parent && $0.name == name
            }) else { return nil }
            parent = place.location
        }
        return parent
    }
}
