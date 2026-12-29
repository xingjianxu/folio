import Foundation
import ImageIO

struct FileCoordinate: Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    init?(_ latitude: Double, _ longitude: Double) {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }

    var label: String {
        String(format: "%.5f°, %.5f°", latitude, longitude)
    }

    static func gps(in data: Data) -> Self? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let lat = gps[kCGImagePropertyGPSLatitude] as? Double, lat >= 0,
              let lon = gps[kCGImagePropertyGPSLongitude] as? Double, lon >= 0,
              let ns = gps[kCGImagePropertyGPSLatitudeRef] as? String, ns == "N" || ns == "S",
              let ew = gps[kCGImagePropertyGPSLongitudeRef] as? String, ew == "E" || ew == "W"
        else { return nil }
        return Self(ns == "S" ? -lat : lat, ew == "W" ? -lon : lon)
    }
}

struct BrowserMap {
    struct Pin: Equatable {
        let coordinate: FileCoordinate
        let ids: [BrowserItem.ID]
    }

    let pins: [Pin]
    let located: [BrowserItem]
    let coordinates: [BrowserItem.ID: FileCoordinate]

    init(items: [BrowserItem], attributes: [BrowserItem.ID: FileCoordinate], photos: [BrowserItem.ID: FileCoordinate]) {
        var coordinates = [BrowserItem.ID: FileCoordinate]()
        var groups = [FileCoordinate: [BrowserItem.ID]]()
        var order = [FileCoordinate]()
        for item in items {
            guard let point = attributes[item.id] ?? photos[item.id] else { continue }
            coordinates[item.id] = point
            if groups[point] == nil { order.append(point) }
            groups[point, default: []].append(item.id)
        }
        self.coordinates = coordinates
        pins = order.map { Pin(coordinate: $0, ids: groups[$0] ?? []) }
        located = items.filter { coordinates[$0.id] != nil }
    }

    /// Resolve each pair within one scope. A collection may override the
    /// global position, but one axis must never come from another scope.
    @MainActor static func attributes(
        items: [BrowserItem], session: AttributeSession?, project: AttributeScope?
    ) -> [BrowserItem.ID: FileCoordinate] {
        guard let session else { return [:] }
        var result = [BrowserItem.ID: FileCoordinate]()
        for scope in [.global, project].compactMap({ $0 }) {
            let fields = session.definitions(scope: scope).filter { $0.valueType == .number }
            func key(_ name: String, _ label: String) -> String? {
                if let field = fields.first(where: { $0.fieldKey == name }) { return field.fieldKey }
                let candidates = fields.filter { $0.label == label || $0.label.lowercased() == name }
                return candidates.count == 1 ? candidates.first?.fieldKey : nil
            }
            guard let lat = key("latitude", "纬度"), let lon = key("longitude", "经度"), lat != lon else { continue }
            let states = session.fieldStateMap(itemKeys: AttributeSession.itemKeys(for: items), scope: scope)
            for item in items {
                let fields = states[AttributeSession.itemKey(for: item)]
                guard case let .number(latitude) = fields?[lat]?.value,
                      case let .number(longitude) = fields?[lon]?.value,
                      let point = FileCoordinate(latitude, longitude) else { continue }
                result[item.id] = point
            }
        }
        return result
    }
}
