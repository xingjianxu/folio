import Foundation
import Testing
@testable import Folio

@MainActor
struct ViewAdaptationTests {
    private let settings = ViewAdaptationSettings(defaults: nil)
    private let templates = ViewTemplateStore(defaults: nil)

    private func items(_ names: [String]) -> [BrowserItem] {
        names.map { BrowserItem(id: $0, name: $0, kind: .file) }
    }

    private func folder(instance: String) -> BrowserLocation {
        var location = FolioLocation()
        location.source.instanceID = instance
        location.source.sourceID = "local"
        location.address.local.kind = .directory
        location.address.local.path = Data([47, 255])
        return BrowserLocation(location)
    }

    @Test func contentRequiresAMajorityOrProjectMarker() {
        #expect(DirectoryContent.identify(in: items(["a.JPG", "b.heic", "photo.txt", ".hidden.mov"])) == .images)
        #expect(DirectoryContent.identify(in: items(["a.MD", "b.pdf", "c.bin"])) == .documents)
        #expect(DirectoryContent.identify(in: items(["a.MOV", "b.m4a", "c.txt"])) == .media)
        #expect(DirectoryContent.identify(in: items(["a.png", "b.png", "Package.swift"])) == .project)
        #expect(DirectoryContent.identify(in: items(["main.rs", "build.rs", "README.md"])) == .project)
        #expect(DirectoryContent.identify(in: items(["a.jpg", "b.bin"])) == nil)
        #expect(DirectoryContent.identify(in: items(["a.jpg", "b.txt"])) == nil)
        #expect(DirectoryContent.identify(in: [BrowserItem(id: "dir", name: "a.jpg", kind: .directory)]) == nil)
        #expect(DirectoryContent.identify(in: []) == nil)
    }

    @Test func directorySwitchOverridesGlobalAndPersistsAcrossInstances() throws {
        let suite = "ViewAdaptationTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = ViewAdaptationSettings(defaults: defaults)
        let here = folder(instance: "one")
        let other = folder(instance: "two")
        #expect(!local.preferences.isEnabled(for: here))
        var preferences = local.preferences
        preferences.directories[here] = true
        preferences.choices[.images] = .template(UUID())
        try local.save(preferences)
        let restored = ViewAdaptationSettings(defaults: defaults)
        #expect(restored.preferences == preferences)
        #expect(restored.preferences.isEnabled(for: here))
        #expect(!restored.preferences.isEnabled(for: other))
        preferences.enabled = true
        preferences.directories[here] = false
        try restored.save(preferences)
        let reopened = ViewAdaptationSettings(defaults: defaults)
        #expect(!reopened.preferences.isEnabled(for: here))
        #expect(reopened.preferences.isEnabled(for: other))
        let key = "FolioViewAdaptation.v1"
        defaults.set(Data([0xFE]), forKey: key)
        let damaged = ViewAdaptationSettings(defaults: defaults)
        #expect(!damaged.isReadable)
        #expect(!damaged.preferences.isEnabled(for: here))
        #expect(throws: CocoaError.self) { try damaged.save(preferences) }
        #expect(defaults.data(forKey: key) == Data([0xFE]))
    }

    @Test func optInUsesAssignedTemplateAndDoesNotOverwriteManualOrInheritedFields() throws {
        let browser = BrowserState(items: items(["a.jpg", "b.png", "report.pdf"]))
        browser.select(["b.png"])
        let root = try #require(browser.currentLocation)
        let automatic = try templates.save(FileViewTemplate(
            name: "原片", fields: FileViewOverrides(kind: .gallery, columns: [.size],
                                                  sort: SortSpec(keys: [.asc(.kind)]))
        ))
        browser.reverseSortOrder()
        let manualSort = browser.sortSpec
        let original = browser.viewConfiguration
        let rule = DirectoryViewRule(overrides: FileViewOverrides(group: GroupSpec(levels: [.asc(.kind)])))
        try templates.saveRule(rule, for: root)
        var preferences = settings.preferences
        preferences.choices[.images] = .template(automatic.id)
        try settings.save(preferences)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewConfiguration == original)
        preferences.directories[root] = true
        try settings.save(preferences)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .gallery)
        #expect(browser.viewColumns == [.size])
        #expect(browser.sortSpec == manualSort)
        #expect(browser.groupSpec == rule.overrides.group)
        #expect(browser.selectedIDs == ["b.png"])
        browser.viewColumns = []
        browser.viewKind = .list
        browser.updateFilter("png")
        preferences.choices[.images] = .preset(.media)
        try settings.save(preferences)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .list)
        #expect(browser.viewColumns.isEmpty)
        #expect(browser.filterQuery == "png")
        #expect(browser.selectedIDs == ["b.png"])
        #expect(templates.rule(for: root) == rule)
    }

    @Test func disabledBrowsingAndUnavailableTemplatesReturnToOrdinaryPresentation() throws {
        let browser = BrowserState(items: items(["a.jpg"]))
        let ordinary = browser.viewConfiguration
        try settings.save(.init(enabled: true))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == DirectoryContent.images.columns)
        #expect(browser.navigate(to: SampleDirectorySource.cover))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == DirectoryContent.documents.columns)
        #expect(browser.navigate(to: SampleDirectorySource.empty))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewConfiguration == ordinary)
        #expect(browser.goBack())
        try settings.save(.init(enabled: true, choices: [.documents: .template(UUID())]))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewConfiguration == ordinary)
        try settings.save(.init(enabled: true))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == DirectoryContent.documents.columns)
        try settings.save(.init())
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewConfiguration == ordinary)
        #expect(browser.goBack())
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewConfiguration == ordinary)
        #expect(browser.adaptationRequest(settings) == nil)
    }

    @Test func namedSnapshotsStayIndependentFromChangingRules() throws {
        let browser = BrowserState(items: items(["a.png"]))
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        try settings.save(.init(enabled: true))
        browser.adaptView(settings: settings, templates: templates)
        try views.saveAs("照片")
        let named = try #require(views.active)
        try settings.save(.init(enabled: true, choices: [.images: .preset(.project)]))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewConfiguration == named.configuration)
        try views.select(nil)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == DirectoryContent.project.columns)
        try views.select(named.id)
        #expect(browser.viewConfiguration == named.configuration)
    }

    @Test func leavingANamedViewDoesNotPinItsColumnsInAnotherDirectory() throws {
        let browser = BrowserState(items: items(["a.png"]))
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        try settings.save(.init(enabled: true))
        browser.adaptView(settings: settings, templates: templates)
        try views.saveAs("照片")
        browser.viewColumns = []
        browser.reverseSortOrder()
        #expect(browser.navigate(to: SampleDirectorySource.cover))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == DirectoryContent.documents.columns)
        #expect(browser.sortSpec == .default)
    }

    @Test func parentAndManualTemplatePrecedeIdentification() throws {
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: SampleDirectorySource.cover)
        let manual = try templates.save(FileViewTemplate(name: "手工", fields: FileViewOverrides(columns: [])))
        try templates.saveRule(DirectoryViewRule(templateID: manual.id), for: SampleDirectorySource.cover)
        try templates.saveRule(DirectoryViewRule(overrides: FileViewOverrides(columns: [.size], sort: .default)),
                               for: SampleDirectorySource.album)
        try settings.save(.init(enabled: true))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == [])
        try templates.remove(manual.id)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == [.size])
        try templates.saveRule(DirectoryViewRule(), for: SampleDirectorySource.album)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == DirectoryContent.documents.columns)
    }

    @Test func explicitBindingsRefreshDescendantsWithoutGlobalDetectionAndRespectOptOut() throws {
        let parent = SampleDirectorySource.album
        let child = SampleDirectorySource.cover
        let browser = BrowserState(source: SampleDirectorySource(), initialLocation: child)
        let original = browser.viewConfiguration
        let first = try templates.save(FileViewTemplate(name: "照片", fields: .init(kind: .grid)))
        let second = try templates.save(FileViewTemplate(name: "文字", fields: .init(kind: .compact)))
        #expect(browser.adaptationRequest(settings, templates: templates) == nil)
        try templates.saveRule(.init(templateID: first.id), for: parent)
        let inherited = try #require(browser.adaptationRequest(settings, templates: templates))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .grid)
        #expect(browser.viewColumns == original.columns)
        try settings.save(.init(enabled: true))
        #expect(browser.adaptationRequest(settings, templates: templates) != inherited)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .grid)
        #expect(browser.viewColumns == DirectoryContent.documents.columns)
        try settings.save(.init())
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == original.columns)
        try templates.saveRule(.init(templateID: second.id), for: child)
        #expect(browser.adaptationRequest(settings, templates: templates) != inherited)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .compact)
        try templates.saveRule(.init(), for: child)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .grid)
        try settings.save(.init(directories: [child: false]))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewConfiguration == original)
        try settings.save(.init())
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .grid)
        browser.viewColumns = [.size]
        let overrides = FileViewOverrides(sort: SortSpec(keys: [.desc(.size)]))
        try templates.saveRule(.init(overrides: overrides), for: child)
        try templates.remove(first.id)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == original.kind)
        #expect(browser.viewColumns == [.size])
        #expect(templates.rule(for: parent) == DirectoryViewRule())
        #expect(browser.sortSpec == original.sort)
        try settings.save(.init(enabled: true))
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.sortSpec == overrides.sort)
        try templates.saveRule(.init(), for: child)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.sortSpec == original.sort)
        #expect(browser.viewColumns == [.size])
    }

    private final class FilteredDirectory: DirectoryClient {
        let location: BrowserLocation
        let files: [BrowserItem]
        var queries: [String] = []

        init(location: BrowserLocation, files: [BrowserItem]) {
            self.location = location
            self.files = files
        }

        func list(_ query: DirectoryQuery) async throws -> BrowserDirectory {
            queries.append(query.text)
            return BrowserDirectory(location: location, name: "Photos", items: files.filter {
                query.text.isEmpty || $0.name.contains(query.text)
            })
        }
    }

    @Test func bindingDuringLiveFilterAppliesImmediatelyAndClassifiesAfterClear() async throws {
        let source = FilteredDirectory(location: folder(instance: "photos"), files: items(["a.png", "b.jpg", "notes.txt"]))
        let browser = BrowserState(client: source)
        await browser.loadPending()
        browser.updateFilter("notes")
        await browser.loadPending()
        let template = try templates.save(FileViewTemplate(
            name: "选片", fields: FileViewOverrides(kind: .grid, filter: FileViewFilter(text: "png"))
        ))
        try templates.saveRule(.init(templateID: template.id), for: source.location)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .grid)
        #expect(browser.filterQuery == "notes")
        #expect(browser.requestID == nil)
        try settings.save(.init(enabled: true))
        let filtered = browser.adaptationRequest(settings, templates: templates)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == FileViewConfiguration().columns)
        browser.updateFilter("")
        await browser.loadPending()
        #expect(browser.adaptationRequest(settings, templates: templates) != filtered)
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewKind == .grid)
        #expect(browser.viewColumns == DirectoryContent.images.columns)
        #expect(browser.filterQuery.isEmpty)
        #expect(browser.requestID == nil)
        #expect(source.queries == ["", "notes", ""])
    }

    @Test func liveFilterDoesNotReclassifyTheFolderOrResubmitAQuery() async throws {
        let source = FilteredDirectory(location: folder(instance: "one"), files: items(["a.png", "b.jpg", "notes.txt"]))
        let browser = BrowserState(client: source)
        let template = try templates.save(FileViewTemplate(
            name: "说明", fields: FileViewOverrides(columns: [.size], filter: FileViewFilter(text: "notes"))
        ))
        try settings.save(.init(enabled: true, choices: [.images: .template(template.id)]))
        #expect(browser.adaptationRequest(settings) == nil)
        await browser.loadPending()
        browser.updateFilter("notes")
        await browser.loadPending()
        #expect(browser.adaptationRequest(settings) == nil)
        browser.updateFilter("")
        await browser.loadPending()
        browser.select(["notes.txt"])
        browser.adaptView(settings: settings, templates: templates)
        await browser.loadPending()
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.viewColumns == [.size])
        #expect(browser.selectedIDs == ["notes.txt"])
        #expect(browser.requestID == nil)
        browser.updateFilter("")
        await browser.loadPending()
        browser.adaptView(settings: settings, templates: templates)
        #expect(browser.filterQuery.isEmpty)
        #expect(browser.requestID == nil)
        #expect(source.queries == ["", "notes", "", "notes", ""])
    }
}
