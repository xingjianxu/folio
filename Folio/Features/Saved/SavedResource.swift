import Foundation

/// Persist identity and native address together. Names and cached permissions
/// cannot identify an object or authorize a later open.
struct SavedResource: Codable, Equatable {
    let reference: FolioActionSource

    init(_ resource: FolioResource) throws {
        try resource.validate()
        var value = FolioActionSource()
        value.id = resource.id
        value.address = resource.address
        reference = value
    }

    var location: FolioLocation {
        var value = FolioLocation()
        value.source = reference.id.source
        value.address = reference.address
        return value
    }

    func matches(_ resource: FolioResource) -> Bool {
        reference.id == resource.id && reference.address == resource.address
    }

    init(from decoder: Decoder) throws {
        reference = try decoder.singleValueContainer().decode(FolioActionSource.self)
        try reference.id.validate()
        try reference.address.validate()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(reference)
    }
}
