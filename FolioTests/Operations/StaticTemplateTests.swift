import Foundation
import Testing
@testable import Folio

@MainActor
struct StaticTemplateTests {
    @Test func fileReferencePersistsByIdentityAndNeverExecutesOrOpensTheCopy() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["source.sh"]) { browser, root in
            let suite = "FolioTemplateTests-" + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let source = root.appending(path: "source.sh")
            let marker = root.appending(path: "executed")
            let script = Data("#!/bin/sh\ntouch '\(marker.path)'\necho {{name}}".utf8)
            try script.write(to: source)
            let item = try #require(browser.visibleItems.first { $0.name == "source.sh" })
            browser.select([item.id])
            BrowserNameCommand.newFile.begin(in: browser)
            let edit = try #require(browser.nameEdit)
            let template = try #require(edit.templateCandidate)
            let store = StaticTemplateStore(defaults: defaults)
            store.save(template)
            store.save(try #require(StaticTemplate(item)))
            let restored = StaticTemplateStore(defaults: defaults)
            #expect(restored.templates == [template])
            edit.draft = CreationDraft(name: "Copy.sh", openAfterCreation: true, template: restored.templates.first)
            let request = try edit.draft.action(for: .newFile, in: edit.location)
                .request(in: template.source.location.source.instanceID)
            #expect(request.kind == .copy && request.name == "Copy.sh")
            #expect(request.sources == [try item.actionSource()])
            #expect(!request.hasInitialContent)
            #expect(throws: ActionFailure.self) { try edit.draft.action(for: .newFolder, in: edit.location) }
            var other = try #require(edit.location.fileLocation)
            other.source.instanceID = "other"
            #expect(throws: ActionFailure.self) { try edit.draft.action(for: .newFile, in: BrowserLocation(other)) }
            #expect(throws: ActionFailure.self) {
                try FileAction.copyTemplate(template.source, name: "x", in: BrowserLocation(other)).request(in: "other")
            }
            browser.select([])
            let handler = Handler()
            await edit.submit(in: browser, opener: BrowserOpen(handler: handler))
            #expect(browser.nameEdit == nil && !handler.opened)
            #expect(!FileManager.default.fileExists(atPath: marker.path))
            let copy = root.appending(path: "Copy.sh")
            #expect(try Data(contentsOf: copy) == script)
            try Data("edited".utf8).write(to: copy)
            restored.remove(template)
            #expect(StaticTemplateStore(defaults: defaults).templates.isEmpty)
            #expect(try Data(contentsOf: source) == script)
        }
    }

    @Test func namedTreePreservesEmptyLevelsAndLiteralNamesAfterConflict() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Existing"]) { browser, root in
            let files = FileManager.default
            let original = root.appending(path: "subfolder")
            try files.createDirectory(at: original.appending(path: "Data/Empty"), withIntermediateDirectories: true)
            let bytes = Data("{{#if ok}}\0${name}".utf8)
            try bytes.write(to: original.appending(path: "Data/{{name}}"))
            let folder = try #require(browser.visibleItems.first { $0.name == "subfolder" })
            browser.select([folder.id])
            BrowserNameCommand.newFolder.begin(in: browser)
            let edit = try #require(browser.nameEdit)
            let template = try #require(edit.templateCandidate)
            edit.draft = CreationDraft(name: "Existing", template: template)
            let opener = BrowserOpen(handler: Handler())
            await edit.submit(in: browser, opener: opener)
            #expect(edit.message?.contains("同名") == true)
            #expect(try Data(contentsOf: root.appending(path: "Existing")) == Data())
            #expect(try files.contentsOfDirectory(atPath: root.path).sorted() == ["Existing", "subfolder"])
            edit.name = "../outside"
            await edit.submit(in: browser, opener: opener)
            #expect(edit.message != nil && browser.nameEdit === edit)
            edit.name = "Project"
            await edit.submit(in: browser, opener: opener)
            #expect(browser.nameEdit == nil)
            let output = root.appending(path: "Project/Data")
            #expect(try files.contentsOfDirectory(atPath: output.appending(path: "Empty").path).isEmpty)
            #expect(try Data(contentsOf: output.appending(path: "{{name}}")) == bytes)
            try Data().write(to: output.appending(path: "{{name}}"))
            #expect(try Data(contentsOf: original.appending(path: "Data/{{name}}")) == bytes)
        }
    }

    @Test func missingOrReplacedTemplateDoesNotCreateAnEmptyFile() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["original"]) { browser, root in
            let files = FileManager.default
            let source = root.appending(path: "original")
            let item = try #require(browser.visibleItems.first { $0.name == "original" })
            let template = try #require(StaticTemplate(item))
            BrowserNameCommand.newFile.begin(in: browser)
            let edit = try #require(browser.nameEdit)
            edit.draft = CreationDraft(name: "Output", template: template)
            try files.moveItem(at: source, to: root.appending(path: "moved"))
            for replaced in [false, true] {
                if replaced { try Data("new".utf8).write(to: source) }
                await edit.submit(in: browser, opener: BrowserOpen(handler: Handler()))
                #expect(edit.message != nil && edit.pendingRequest == nil)
                #expect(browser.nameEdit === edit)
                #expect(!files.fileExists(atPath: root.appending(path: "Output").path))
            }
            let actions = try #require(browser.localFiles?.actions)
            #expect(try await actions.listJobs(activeOnly: false).isEmpty)
            let store = StaticTemplateStore(defaults: nil)
            store.save(template)
            browser.retryLoad()
            await browser.loadPending()
            let replacement = try #require(browser.visibleItems.first { $0.name == "original" })
            let updated = try #require(StaticTemplate(replacement))
            #expect(updated.source != template.source)
            store.save(updated)
            #expect(store.templates == [updated])
        }
    }

    private final class Handler: SystemFileOpening {
        var opened = false
        func chooseApplication() async -> URL? { nil }
        func open(_ url: URL, with application: URL?) async throws -> URL? {
            opened = true
            return nil
        }
    }
}
