import Foundation
import Testing
@testable import Folio

struct PaneTransferTests {
    private func folder(_ path: String, instance: String = "fixture") -> FolioResource {
        var resource = FolioResource()
        resource.id.source.instanceID = instance
        resource.id.source.sourceID = "local"
        resource.id.objectID = path
        resource.address.local.kind = .directory
        resource.address.local.path = Data(path.utf8)
        resource.capabilities.read = true
        resource.capabilities.write = true
        resource.capabilities.list = true
        resource.capabilities.delete = true
        return resource
    }

    private func selection(_ resources: FolioResource...) -> TransferSelection {
        TransferSelection(origin: folder("/in"), items: resources.map {
            BrowserItem(id: $0.id.objectID, name: "display", kind: .directory, resource: $0)
        })
    }

    @Test func symlinksNeedRealReadableOriginalsAndExplicitTargetSupport() throws {
        var original = folder("/in/folder")
        original.capabilities.delete = false
        var out = folder("/out")
        #expect(selection(original).problem(.createSymlink, destination: out)?.contains("不支持") == true)
        out.capabilities.createSymlink = true
        let transfer = selection(original)
        #expect(transfer.problem(.createSymlink, destination: out) == nil)
        let action = TransferKind.createSymlink.action(transfer.items, to: out.transferLocation)
        let request = try action.request(in: "fixture")
        #expect(request.kind == .createSymlink && request.sources.first?.address == original.address)
        #expect(!request.hasName && request.destination.address == out.address)
        #expect(throws: ActionFailure.self) { try action.request(in: "foreign") }
        out.capabilities.write = false
        #expect(transfer.problem(.createSymlink, destination: out) != nil)
        out.capabilities.write = true
        out.id.source.instanceID = "other"
        #expect(transfer.problem(.createSymlink, destination: out)?.contains("实例") == true)
        out.id.source.instanceID = "fixture"
        out.address.virtual.kind = .collection
        #expect(transfer.problem(.createSymlink, destination: out) != nil)
        original.address.local.kind = .symlink
        #expect(selection(original).problem(.createSymlink, destination: nil) != nil)
        original.address.virtual.kind = .staging
        #expect(selection(original).problem(.createSymlink, destination: nil) != nil)
        original.address.archiveMember.archiveID = "zip"
        #expect(selection(original).problem(.createSymlink, destination: nil) != nil)
    }

    @Test func sourceCapabilitiesApplyToEveryItem() {
        let first = folder("/in/a")
        var second = folder("/in/b")
        let out = folder("/out")
        #expect(selection().problem(.copy, destination: out) != nil)
        second.capabilities.delete = false
        #expect(selection(first, second).problem(.copy, destination: out) == nil)
        #expect(selection(first, second).problem(.move, destination: out) != nil)
        second.capabilities.list = false
        #expect(selection(first, second).problem(.copy, destination: out) != nil)
        second.capabilities.list = true
        second.capabilities.read = false
        #expect(selection(first, second).problem(.copy, destination: out) != nil)
    }

    @Test(arguments: [TransferKind.copy, .move])
    func rejectsOtherInstanceAndUnavailableOrRecursiveDestinations(kind: TransferKind) {
        let source = folder("/in/src")
        let transfer = selection(source)
        var out = folder("/out")
        #expect(transfer.problem(kind, destination: out) == nil)
        #expect(transfer.problem(kind, destination: folder("/out", instance: "other"))?.contains("实例") == true)
        #expect(selection(folder("/in/src", instance: "other")).problem(kind, destination: out) != nil)
        #expect(transfer.problem(kind, destination: transfer.origin) != nil)
        #expect(transfer.problem(kind, destination: source) != nil)
        #expect(transfer.problem(kind, destination: folder("/in/src/child")) != nil)
        #expect(transfer.problem(kind, destination: folder("/in/src2")) == nil)
        out.capabilities.write = false
        #expect(transfer.problem(kind, destination: out) != nil)
        out.capabilities.write = true
        out.address.local.kind = .file
        #expect(transfer.problem(kind, destination: out) != nil)
    }

    @Test func destinationPreservesPathBytesAcrossConfirmation() throws {
        var folder = folder("/out")
        folder.address.local.path.append(0xFF)
        let location = try #require(folder.transferLocation.fileLocation)
        #expect(location.address == folder.address)
        #expect(location.source == folder.id.source)
    }

    @MainActor
    @Test func unconnectedPaneCannotSubmitOrImplyASinglePanePicker() {
        let source = BrowserState(client: nil)
        let target = BrowserState(client: nil)
        #expect(PaneTransfer(.copy, source: source, target: target) == nil)
        #expect(PaneTransfer(.move, source: source, target: nil) == nil)
    }
}
