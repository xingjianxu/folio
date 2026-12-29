#if os(macOS)
import Foundation
import os
import Testing
@testable import Folio

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct FileEditSessionTests {
    @Test func savesRefreshTheSelectionPreviewAndVersionAndCanRestoreOldContent() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["notes.md"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let file = root.appending(path: "notes.md")
            let original = Data("原文".utf8)
            try original.write(to: file)
            let old = try #require(browser.visibleItems.first { $0.name == "notes.md" })
            browser.select([old.id])
            let location = try #require(browser.currentLocation?.fileLocation)
            _ = try await localFiles.actions.historyPolicy(location, days: 1)
            let edit = try await FileEditSession.begin(old, using: localFiles)
            #expect(edit.draft == original)
            #expect(!edit.hasChanges)
            _ = try await edit.save()
            #expect(try await localFiles.actions.history().isEmpty)

            let results = OSAllocatedUnfairLock(initialState: [FolioJobItemResult]())
            let token = NotificationCenter.default.addObserver(forName: .folioEditSaved, object: nil, queue: nil) { notice in
                if let result = notice.object as? FolioJobItemResult {
                    results.withLock { $0.append(result) }
                }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            let previous = try SavedResource(#require(old.resource))
            let pinned = ToolPane(content: .preview(.local(previous)), follow: .independent)
            var unrelated = try #require(old.resource)
            unrelated.id.objectID += "-another"
            let other = try SavedResource(unrelated)
            let samePath = ToolPane(content: .preview(.local(other)), follow: .independent)
            let text = "保存完成\r\n第二行"
            edit.draft = Data(text.utf8)
            let saved = try await edit.save(in: browser)
            #expect(!edit.hasChanges && !edit.isSaving && edit.recoveryWarning == nil)
            #expect(saved.id != old.id)
            #expect(try Data(contentsOf: file) == edit.draft)
            await browser.loadPending()
            #expect(browser.selectedIDs == [saved.id])
            #expect(browser.selectedItems.first?.resource == saved.resource)
            let reference = try SavedResource(#require(saved.resource))
            let result = try #require(results.withLock { $0.first { $0.source == previous.reference } })
            pinned.refreshPreview(after: result)
            samePath.refreshPreview(after: result)
            #expect(pinned.content == .preview(.local(reference)))
            #expect(samePath.content == .preview(.local(other)))
            let request = PreviewRequest(reference: reference, revision: saved.resource, localFiles: localFiles)
            guard case .text(.markup, let preview) = try await request.load(item: saved, localFiles: localFiles) else {
                Issue.record("Missing refreshed preview")
                return
            }
            #expect(preview.value == text)
            let first = try #require(try await localFiles.actions.history().first?.job.summary)
            #expect(first.kind == .saveEdit && first.kind.operationName == "保存编辑")
            edit.draft = Data()
            try await edit.save()
            #expect(try Data(contentsOf: file).isEmpty)
            let latest = try #require(try await localFiles.actions.history().first?.job.summary)
            #expect(first.jobID != latest.jobID)
            try await localFiles.actions.restoreSafety(latest, index: 0)
            #expect(try Data(contentsOf: file) == Data(text.utf8))
        }
    }

    @Test(arguments: [true, false], ["keep", "clear", "switch"])
    func replacementFollowsSelectionUnlessUserChangedIt(directoryFirst: Bool, action: String) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["History.txt", "Other.txt"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let original = try #require(browser.visibleItems.first { $0.name == "History.txt" })
            let other = try #require(browser.visibleItems.first { $0.name == "Other.txt" })
            let edit = try await FileEditSession.begin(original, using: localFiles)
            browser.select([original.id])
            let selection = try #require(browser.selectionForSaving(original))
            edit.draft = try #require("Updated Café\r\nLine\rFinal\n".data(using: .isoLatin1))

            // Hold the real receipt until the replacement snapshot is either
            // installed or queued. No timing assumptions about FSEvents.
            let saved = try await edit.save()
            #expect(try Data(contentsOf: root.appending(path: "History.txt")) == edit.draft)
            try #require(saved.id != original.id)
            browser.retryLoad()
            if directoryFirst {
                await browser.loadPending()
                try #require(browser.selectedIDs.isEmpty && browser.focusedID == nil)
            } else {
                await browser.refreshAfterSaving(saved, selection: selection)
                try #require(browser.pendingOutput == saved.resource)
            }
            switch action {
            case "clear": browser.select([])
            case "switch": browser.select([other.id])
            default: break
            }
            if directoryFirst {
                await browser.refreshAfterSaving(saved, selection: selection)
            } else {
                await browser.loadPending()
            }
            #expect(browser.pendingOutput == nil && browser.errorMessage == nil)
            if action == "clear" {
                #expect(browser.selectedIDs.isEmpty && browser.focusedID == nil)
                #expect(PanePreview(selectionIn: browser) == nil)
            } else {
                let expected = action == "switch" ? other : saved
                let reference = try SavedResource(#require(expected.resource))
                #expect(browser.selectedIDs == [expected.id] && browser.focusedID == expected.id)
                #expect(PanePreview(selectionIn: browser) == .local(reference))
                if action == "keep" {
                    let preview = PreviewRequest(reference: reference, revision: saved.resource, localFiles: localFiles)
                    guard case .text(.source, let text) = try await preview.load(item: nil, localFiles: localFiles) else {
                        Issue.record("Missing text in the following preview pane")
                        return
                    }
                    #expect(text.bytes == edit.draft)
                }
            }
        }
    }

    @Test(arguments: ["in-place", "replacement", "read-only"])
    func rejectsStaleVersionAndKeepsDraft(change: String) async throws {
        try await LocalBrowserFixture.withBrowser(files: ["file.txt"]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let file = root.appending(path: "file.txt")
            try Data("original".utf8).write(to: file)
            let old = try #require(browser.visibleItems.first { $0.name == "file.txt" })
            let edit = try await FileEditSession.begin(old, using: localFiles)
            let draft = Data("draft".utf8)
            edit.draft = draft
            switch change {
            case "replacement": try Data("external".utf8).write(to: file, options: .atomic)
            case "read-only": try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
            default: try Data("external".utf8).write(to: file)
            }
            let expected = try Data(contentsOf: file)
            await #expect(throws: ActionFailure.self) { try await edit.save(in: browser) }
            #expect(edit.draft == draft && edit.hasChanges && !edit.isSaving)
            #expect(edit.item.id == old.id)
            #expect(try Data(contentsOf: file) == expected)
            if change == "read-only" {
                await #expect(throws: ActionFailure.self) { try await FileEditSession.begin(old, using: localFiles) }
            }
            #expect(try await localFiles.actions.history().isEmpty)
        }
    }

    @Test(arguments: ["photo.png", "pages.pdf"])
    func largeBinaryPayloadsAndCompetingSessions(name: String) async throws {
        try await LocalBrowserFixture.withBrowser(files: [name]) { browser, root in
            let localFiles = try #require(browser.localFiles)
            let file = root.appending(path: name)
            let old = try #require(browser.visibleItems.first { $0.name == name })
            let first = try await FileEditSession.begin(old, using: localFiles)
            let second = try await FileEditSession.begin(old, using: localFiles)
            var data = Data(repeating: 0xff, count: 4_300_001)
            data[1 << 20] = 0
            first.draft = data
            try await first.save()
            #expect(try Data(contentsOf: file) == data)
            #expect(first.recoveryWarning != nil)
            second.draft = Data([0, 42])
            await #expect(throws: ActionFailure.self) { try await second.save() }
            #expect(second.hasChanges && second.draft == Data([0, 42]))
            #expect(try Data(contentsOf: file) == data)
            #expect(try await localFiles.actions.history().count == 1)
        }
    }
}
#endif
