import Foundation
import Testing
@testable import Folio

struct DragPolicyTests {
    private func folder(_ path: String) -> FolioResource {
        var resource = FolioResource()
        resource.id.source.instanceID = "fixture"
        resource.id.source.sourceID = "local"
        resource.id.objectID = path
        resource.address.local.path = Data(path.utf8)
        resource.address.local.kind = .directory
        resource.capabilities.read = true
        resource.capabilities.list = true
        resource.capabilities.write = true
        resource.capabilities.delete = true
        return resource
    }

    private func selection(_ items: FolioResource...) -> TransferSelection {
        TransferSelection(origin: folder("/in"), items: items.map {
            BrowserItem(id: $0.id.objectID, name: "display", kind: .directory, resource: $0)
        })
    }

    private func noProbe(_ resource: FolioResource) -> dev_t? {
        Issue.record("Unexpected volume lookup for \(resource.id)")
        return 1
    }

    @Test func oneActionForAllVolumesAndModifierOverrides() {
        let out = folder("/out")
        let first = folder("/in/a")
        let second = folder("/in/b")
        let both = selection(first, second)
        let mixed: (FolioResource) -> dev_t? = { $0.id == second.id ? 2 : 1 }
        #expect(DragPolicy.resolve(both, to: out, in: "fixture", volume: { _ in 1 }) == .perform(.move))
        #expect(DragPolicy.resolve(selection(second), to: out, in: "fixture", volume: mixed) == .perform(.copy))
        #expect(DragPolicy.resolve(both, to: out, in: "fixture", volume: mixed) == .perform(.copy))
        #expect(DragPolicy.resolve(both, to: out, in: "fixture", modifiers: .option,
                                   volume: { _ in 1 }) == .perform(.copy))
        #expect(DragPolicy.resolve(both, to: out, in: "fixture", modifiers: .command,
                                   volume: mixed) == .perform(.move))
        #expect(DragPolicy.resolve(both, to: out, in: "fixture", modifiers: [.command, .option],
                                   volume: mixed) == .ask([.copy, .move]))
    }

    @Test(arguments: [DragPolicy.Modifiers(), .option, .command, [.option, .command]])
    func secondaryAlwaysAsksForAvailableActions(modifiers: DragPolicy.Modifiers) {
        var item = folder("/in/a")
        func drop() -> DragPolicy.Decision {
            DragPolicy.resolve(selection(item), to: folder("/out"), in: "fixture",
                               button: .secondary, modifiers: modifiers, volume: { _ in 1 })
        }
        #expect(drop() == .ask([.copy, .move]))
        item.capabilities.delete = false
        #expect(drop() == .ask([.copy]))
    }

    @Test func readOnlyOriginOrOneUndeletableEntryPreventsMoving() {
        var item = folder("/in/b")
        item.capabilities.delete = false
        var origin = folder("/in")
        origin.capabilities.write = false
        let first = folder("/in/a")
        for drag in [selection(first, item), TransferSelection(origin: origin, items: selection(first).items)] {
            let out = folder("/out")
            #expect(DragPolicy.resolve(drag, to: out, in: "fixture", volume: { _ in 1 }) == .perform(.copy))
            #expect(DragPolicy.resolve(drag, to: out, in: "fixture", modifiers: .command,
                                       volume: { _ in 1 }).rejected)
        }
    }

    @Test func instanceMismatchRejectsWholeDragBeforeAnyVolumeLookup() {
        let local = folder("/in/a")
        let out = folder("/out")
        var foreign = folder("/in/b")
        foreign.id.source.instanceID = "other"
        for button in [DragPolicy.Button.primary, .secondary] {
            for modifiers in [DragPolicy.Modifiers(), .option, .command] {
                for (drag, target) in [(selection(local), foreign), (selection(local, foreign), out)] {
                    let decision = DragPolicy.resolve(drag, to: target, in: "fixture", button: button,
                                                      modifiers: modifiers, volume: noProbe)
                    guard case let .reject(reason) = decision else {
                        Issue.record("Cross-instance operation allowed")
                        continue
                    }
                    #expect(reason.contains("实例"))
                }
            }
        }
        #expect(DragPolicy.resolve(selection(local), to: out, in: "other", volume: noProbe).rejected)
    }

    @Test func instanceIDsMustMatchByteForByteEvenForOneItemInTheBatch() {
        let instance = "Café"
        var origin = folder("/in")
        var out = folder("/out")
        var first = folder("/in/a")
        var other = folder("/in/b")
        origin.id.source.instanceID = instance
        out.id.source.instanceID = instance
        first.id.source.instanceID = instance
        other.id.source.instanceID = "Cafe\u{301}"
        let drag = TransferSelection(origin: origin, items: selection(first, other).items)
        #expect(DragPolicy.resolve(drag, to: out, in: instance, volume: noProbe).rejected)
    }

    @Test func invalidAndUnwritableDestinationsNeverOfferAnAction() {
        let drag = selection(folder("/in/a"))
        var readOnly = folder("/out")
        readOnly.capabilities.write = false
        var missingID = folder("/out")
        missingID.id.objectID = ""
        var file = folder("/out")
        file.address.local.kind = .file
        for target in [nil, readOnly, missingID, file, drag.origin, folder("/in/a/b")] {
            #expect(DragPolicy.resolve(drag, to: target, in: "fixture", volume: noProbe).rejected)
            #expect(DragPolicy.resolve(drag, to: target, in: "fixture", button: .secondary,
                                       volume: noProbe).rejected)
        }
    }

    @Test func invalidSelectionAndUnavailableVolumesDoNotImplyAMove() {
        var item = folder("/in/a")
        let out = folder("/out")
        item.capabilities.list = false
        #expect(DragPolicy.resolve(selection(item), to: out, in: "fixture", volume: noProbe).rejected)
        #expect(DragPolicy.resolve(selection(), to: out, in: "fixture", volume: noProbe).rejected)
        item.capabilities.list = true
        for unknown in [item, out] {
            #expect(DragPolicy.resolve(selection(item), to: out, in: "fixture",
                                       volume: { $0.id == unknown.id ? nil : 1 }).rejected)
        }
    }

    @Test func localLookupChecksDirectoryTypeAndLossOfTarget() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        let source = root.appending(path: "in/a")
        let target = root.appending(path: "out")
        let parent = source.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try Data("fixture".utf8).write(to: source)
        try manager.createDirectory(at: target, withIntermediateDirectories: false)
        var file = folder(source.path)
        file.address.local.kind = .file
        let item = BrowserItem(id: file.id.objectID, name: "display", kind: .file, resource: file)
        let drag = TransferSelection(origin: folder(parent.path), items: [item])
        let out = folder(target.path)
        #expect(DragPolicy.resolve(drag, to: out, in: "fixture") == .perform(.move))
        try manager.removeItem(at: target)
        #expect(DragPolicy.resolve(drag, to: out, in: "fixture").rejected)
        try manager.createSymbolicLink(at: target, withDestinationURL: parent)
        #expect(DragPolicy.resolve(drag, to: out, in: "fixture").rejected)
    }
}

private extension DragPolicy.Decision {
    var rejected: Bool {
        if case .reject = self { return true }
        return false
    }
}
