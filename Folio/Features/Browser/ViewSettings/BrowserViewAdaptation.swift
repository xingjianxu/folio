import Foundation

/// Per-tab state. Never save a resolved automatic value as a directory rule.
/// Comparing with the previous presentation also detects explicit resets to
/// the default value (for example, clearing a template's filter).
struct BrowserViewAdaptation {
    let location: BrowserLocation
    var content: DirectoryContent?
    var needsClassification = true
    var applied = FileViewConfiguration()
    var manual = FileViewOverrides()

    mutating func captureEdits(_ view: FileViewConfiguration) {
        if view.kind != applied.kind { manual.kind = view.kind }
        if view.columns != applied.columns { manual.columns = view.columns }
        if view.sort != applied.sort { manual.sort = view.sort }
        if view.group != applied.group { manual.group = view.group }
        if view.filter != applied.filter { manual.filter = view.filter }
    }

    func preservingEdits(in view: FileViewConfiguration) -> FileViewConfiguration {
        FileViewConfiguration(kind: manual.kind ?? view.kind, columns: manual.columns ?? view.columns,
                              sort: manual.sort ?? view.sort, filter: manual.filter ?? view.filter,
                              group: manual.group ?? view.group)
    }
}

extension BrowserState {
    private var adaptableLocation: BrowserLocation? {
        guard case .location(let location) = viewSource, location.collectionID == nil,
              listing.hasDirectory, listing.collection == nil else { return nil }
        return listing.location
    }

    var adaptableDirectory: BrowserDirectory? {
        guard case .location(let location) = viewSource, location.collectionID == nil,
              directory?.collection == nil else { return nil }
        return directory
    }

    struct AdaptationRequest: Equatable {
        let browser: ObjectIdentifier
        let location: BrowserLocation
        let enabled: Bool
        let unfiltered: Bool
        let templateRevision: Int
        let choices: [DirectoryContent: ViewAdaptationSettings.Choice]?
    }

    /// Defer changes during navigation, failed reads and named-view editing.
    /// The browser observes this request even in a second window or a restored tab.
    @MainActor
    func adaptationRequest(_ settings: ViewAdaptationSettings, templates: ViewTemplateStore = .shared) -> AdaptationRequest? {
        guard let location = adaptableLocation, namedViewID == nil, requestID == nil,
              failedLocation == nil, canSaveView else { return nil }
        // A local opt-out also suppresses explicit and inherited templates.
        let bound = settings.preferences.directories[location] != false && templates.boundTemplate(for: location) != nil
        let unfiltered = !isLive || filterQuery.isEmpty
        // An explicit rule can apply immediately, even before the first
        // unfiltered snapshot needed for automatic content detection.
        if !unfiltered, !bound, adaptation?.location != location { return nil }
        let automatic = settings.preferences.isEnabled(for: location)
        let enabled = automatic || bound
        guard enabled || adaptation != nil else { return nil }
        return AdaptationRequest(browser: ObjectIdentifier(self), location: location, enabled: enabled,
                                 unfiltered: unfiltered, templateRevision: templates.revision,
                                 choices: automatic ? settings.preferences.choices : nil)
    }

    @MainActor
    func adaptView(settings: ViewAdaptationSettings, templates: ViewTemplateStore) {
        guard let request = adaptationRequest(settings, templates: templates), let directory = adaptableDirectory else { return }
        let current = viewConfiguration
        var session: BrowserViewAdaptation
        if var existing = adaptation, existing.location == request.location {
            existing.captureEdits(current)
            session = existing
        } else {
            session = BrowserViewAdaptation(location: request.location)
            if let previous = adaptation {
                session.manual = previous.manual
                if !request.unfiltered { session.manual.filter = current.filter }
            } else {
                session.captureEdits(current)
            }
        }
        if request.enabled, request.unfiltered, session.needsClassification {
            session.content = DirectoryContent.identify(in: directory.items)
            session.needsClassification = false
        }
        let resolved = request.enabled
            ? settings.resolve(directory: request.location, content: session.content,
                               templates: templates, global: FileViewConfiguration())
            : FileViewConfiguration()
        var next = session.preservingEdits(in: resolved)
        next.sort = next.sort.forDirectory
        next.iconSize = current.iconSize
        next.calendarField = current.calendarField
        next.timeline = current.timeline
        next.listLayout = current.listLayout
        next.listNameWidth = current.listNameWidth
        session.applied = next
        adaptation = request.enabled ? session : nil
        guard current != next else { return }
        if current.filter != next.filter || current.sort != next.sort {
            applyViewConfiguration(next, for: .location(request.location))
        } else {
            // Column-only changes need no new result version or selection.
            viewKind = next.kind
            viewColumns = next.columns
            groupSpec = next.group
        }
    }
}
