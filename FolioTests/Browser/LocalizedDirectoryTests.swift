import Foundation
import Testing
@testable import Folio

@MainActor
struct LocalizedDirectoryTests {
    private func makeDirectory(in folder: URL) throws -> URL {
        let directory = folder.appending(path: "Examples.localized")
        let translations = directory.appending(path: ".localized")
        try FileManager.default.createDirectory(at: translations, withIntermediateDirectories: true)
        let languages = Locale.preferredLanguages + ["zh_CN", "zh-Hans", "en"]
        for language in Set(languages + languages.compactMap { $0.split(separator: "-").first.map(String.init) }) {
            try #""Examples" = "示例目录";"#.write(to: translations.appending(path: language + ".strings"),
                                               atomically: true, encoding: .utf16)
        }
        return directory
    }

    @Test func translatedNamePreservesNavigationAndFileOperations() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let directory = try makeDirectory(in: folder)
            let expected = FileManager.default.displayName(atPath: directory.path)
            try #require(expected == "示例目录")
            browser.retryLoad()
            await browser.loadPending()
            let item = try #require(browser.visibleItems.first { $0.name == expected })
            let destination = try #require(item.destination)
            #expect(destination.nativeDirectoryPath == directory.path)
            let tree = DirectoryTree(roots: [destination])
            #expect(tree.roots.first?.name == expected)
            let selection = try #require(CopyAsSelection(items: [item], location: browser.currentLocation))
            #expect(selection.text(.name) == directory.lastPathComponent)
            #expect(selection.text(.path) == directory.path)
            #expect(ArchiveOperation.create([item]).defaults.name == "Examples.localized.zip")
            browser.select([item.id])
            BrowserNameCommand.rename.begin(in: browser)
            #expect(browser.nameEdit?.name == directory.lastPathComponent)
            browser.nameEdit = nil
            browser.navigate(to: destination)
            await browser.loadPending()
            #expect(browser.directory?.name == expected)
            #expect(browser.tabTitle == expected)
            #expect(browser.currentLocation == destination)
            #expect(BreadcrumbPath(location: destination).text == directory.path)
            #expect(BreadcrumbPath(location: destination).components.last?.displayName == expected)
        }
    }

    @Test func copyPreservesDirectoryNameAndTranslations() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let directory = try makeDirectory(in: folder)
            let source = try #require(browser.localFiles)
            let listing = try await source.list(.init(location: nil, ascending: true, text: "", locate: false))
            let item = try #require(listing.items.first { $0.name == "示例目录" })
            let target = try #require(listing.items.first { $0.name == "subfolder" }?.destination)
            let job = try await source.actions.submit(.copy([item], to: target))
            let done = try await source.actions.watch(job.summary)
            #expect(done.summary.state == .succeeded)
            let copy = folder.appending(path: "subfolder").appending(path: directory.lastPathComponent)
            #expect(FileManager.default.fileExists(atPath: copy.appending(path: ".localized/en.strings").path))
            #expect(FileManager.default.displayName(atPath: copy.path) == "示例目录")
            try await source.actions.prepareToQuit()
        }
    }

    @Test func missingTranslationAndOrdinaryNamesFollowDirectoryRules() async throws {
        try await LocalBrowserFixture.withBrowser(files: ["Note.localized"]) { browser, folder in
            let files = FileManager.default
            let directory = folder.appending(path: "Missing.localized")
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            let hidden = folder.appending(path: ".Hidden.localized")
            try files.createDirectory(at: hidden, withIntermediateDirectories: false)
            let source = try #require(browser.localFiles)
            let listing = try await source.list(.init(location: nil, ascending: true, text: "", locate: false,
                                                      excludeHidden: true))
            let expected = files.displayName(atPath: directory.path)
            #expect(Set(listing.items.map(\.name)) == ["Note.localized", "subfolder", expected])
            #expect(listing.hiddenCount == 1)
        }
    }

    @Test func filtersMatchBothNamesAndVisibilityUsesDiskName() async throws {
        try await LocalBrowserFixture.withBrowser(files: []) { browser, folder in
            let directory = try makeDirectory(in: folder)
            let source = try #require(browser.localFiles)
            let current = try #require(browser.currentLocation)
            for prefix in ["示例", "Exam"] {
                let query = DirectoryQuery(location: current, ascending: true, text: prefix, locate: false)
                let listing = try await source.list(query)
                let item = try #require(listing.items.first)
                #expect(item.name == "示例目录")
                #expect(item.highlights.map { String(item.name[$0]) }.joined() == (prefix == "示例" ? prefix : ""))
                let draft = folder.appending(path: prefix).path
                let request = try #require(PathCompletion(draft: draft, destination: BreadcrumbPath.resolve(draft, from: current),
                                                          current: current))
                let places = try await request.matches(using: source)
                #expect(places.map(\.name) == ["示例目录"])
                #expect(places.first?.location.nativeDirectoryPath == directory.path)
            }
            try Data("Examples.localized\n".utf8).write(to: folder.appending(path: ".gitignore"))
            var request = DirectoryQuery(location: current, ascending: true, text: "", locate: false, excludeHidden: true)
                .request(at: source.context.initialLocation, offset: 0, limit: 128)
            request.visibility.respectGitignore = true
            let page = try await source.context.page(request)
            #expect(page.entries.map(\.resource.displayName) == ["subfolder"])
        }
    }
}
