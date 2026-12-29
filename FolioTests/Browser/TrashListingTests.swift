import Foundation
import Testing
@testable import Folio

@MainActor
struct TrashListingTests {
    private var source: FolioSourceKey {
        var key = FolioSourceKey()
        key.instanceID = "fixture"
        key.sourceID = "local"
        return key
    }

    private func batch(_ device: String, _ id: String) -> FolioTrashVolume {
        var volume = FolioTrashVolume()
        volume.deviceID = Data(device.utf8)
        volume.displayName = device
        var entry = FolioTrashEntry()
        entry.resource.id.source = source
        entry.resource.id.objectID = id
        entry.resource.address.local.kind = .file
        entry.resource.address.local.path = Data("/\(device)/\(id).txt".utf8)
        entry.resource.displayName = "\(id).txt"
        volume.entries = [entry]
        return volume
    }

    @Test func filterBatchesByDevicePreservingRawAddressesAndUnknownFields() throws {
        var first = batch("A", "one")
        first.entries[0].original.source = source
        first.entries[0].original.address.local.kind = .file
        first.entries[0].original.address.local.path = Data("/原文件.txt".utf8)
        first.entries[0].resource.sizeBytes = 0
        first.entries[0].deletedUnixMillis = 1500
        var listing = TrashListing(source: source)
        try listing.append(first)
        try listing.append(batch("A", "two"))
        let second = batch("B", "three")
        try listing.append(second)
        #expect(listing.filtered(by: nil).count == 2)
        let items = try #require(listing.filtered(by: first.deviceID).first?.entries)
        #expect(items.count == 2)
        #expect(items[0].deletedAt == Date(timeIntervalSince1970: 1.5))
        #expect(items[0].resource.hasSizeBytes && items[0].resource.sizeBytes == 0)
        #expect(items[0].originalPath == "/原文件.txt")
        #expect(items[0].resource.address.local.path == Data("/A/one.txt".utf8))
        #expect(items[1].originalPath == nil && items[1].deletedAt == nil)
        #expect(!items[1].resource.hasSizeBytes)
        #expect(listing.filtered(by: second.deviceID) == [second])
        #expect(listing.filtered(by: Data("absent".utf8)).isEmpty)
    }

    @Test func restoreOnlySendsVisibleIdentitiesAndOptionalDirectory() throws {
        var first = batch("A", "one").entries[0]
        first.resource.address.local.path.append(0xff)
        first.original.source = source
        first.original.address.local.kind = .file
        first.original.address.local.path = Data("/original.txt".utf8)
        let second = batch("B", "two").entries[0]
        let actions = TrashActions()
        actions.selection = [first.resource.id, second.resource.id]
        #expect(actions.selected(in: [first]).isEmpty)
        let selection = actions.selected(in: [first, second])
        let items = selection.map(\.browserItem)
        let original = try FileAction.restore([items[0]], to: nil).request(in: source.instanceID)
        #expect(original.kind == .restore && !original.hasDestination && !original.hasName)
        #expect(original.sources[0].address == first.resource.address)
        var destination = FolioLocation()
        destination.source = source
        destination.address.local.kind = .directory
        destination.address.local.path = Data("/out".utf8)
        let target = try FileAction.restore(items, to: BrowserLocation(destination)).request(in: source.instanceID)
        #expect(target.sources.map(\.id) == [first.resource.id, second.resource.id])
        #expect(target.destination == destination)
        #expect(throws: ActionFailure.self) {
            try FileAction.restore(items, to: nil).request(in: "other")
        }
    }

    @Test func limitsDistinguishEmptyUnsupportedAndInaccessible() {
        var volume = FolioTrashVolume()
        #expect(volume.limitation == nil)
        volume.error = .unsupported
        #expect(volume.limitation?.contains("永久") == true)
        volume.error = .accessDenied
        #expect(volume.limitation?.contains("无权") == true)
        #expect(volume.limitation?.contains("永久") == false)
    }

    @Test func rejectMismatchedResourceAndOriginAndRepeatedIdentity() throws {
        var listing = TrashListing(source: source)
        var wrong = batch("A", "one")
        wrong.entries[0].resource.id.source.instanceID = "other"
        #expect(throws: InvalidBrowse.self) { try listing.append(wrong) }
        var mixed = batch("B", "two")
        mixed.entries[0].original.address = mixed.entries[0].resource.address
        mixed.entries[0].original.source = source
        mixed.entries[0].original.source.sourceID = "another"
        #expect(throws: InvalidBrowse.self) { try listing.append(mixed) }
        let actual = batch("A", "one")
        try listing.append(actual)
        #expect(throws: InvalidBrowse.self) { try listing.append(actual) }
        #expect(listing.volumes == [actual])
    }
}
