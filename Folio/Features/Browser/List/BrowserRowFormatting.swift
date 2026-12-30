import SwiftUI

/// A profile scoped to one list. Later entries break ties. Only the properties
/// explicitly set by the winning rule replace styles from earlier matches.
struct BrowserRowFormatting: Equatable {
    private var rules: [FormattingRule] = []
    private var gitRules: [FormattingRule] = []
    var needsGit: Bool { !gitRules.isEmpty }
    private(set) var needsTags = false
    var isEmpty: Bool { rules.isEmpty }

    init() {}

    init(profile: SettingsProfile, space: UUID?, highContrast: Bool = false) {
        guard !highContrast, profile[.formattingEnabled] == .flag(true),
              case let .formatting(saved) = profile[.formatting] else { return }
        rules = saved.filter { $0.enabled && ($0.scope != .space || $0.target == space?.uuidString) }
            .sorted { $0.priority < $1.priority }
        gitRules = rules.filter { rule in
            rule.conditions.contains { $0.kind == .gitClean || $0.kind == .gitDirty }
        }
        needsTags = rules.contains { rule in rule.conditions.contains { $0.kind == .tag } }
    }

    func gitFolder(for item: BrowserItem) -> BrowserLocation? {
        guard needsGit, let folder = item.destination,
              gitRules.contains(where: { $0.includes(item) }) else { return nil }
        return folder
    }

    struct Facts {
        let item: BrowserItem
        var directorySize: DirectorySizeStatus = .unmeasured
        var listedAsEmpty = false
        var tags: [String] = []
        var git: SidebarGitBadge?
        var now = Date()

        func matches(_ condition: FormattingRule.Condition) -> Bool {
            let value = condition.value
            switch condition.kind {
            case .file: return item.kind == .file && item.resource?.address.local.kind != .symlink
            case .directory: return item.kind == .directory
            case .suffix:
                return item.kind != .directory && (item.name as NSString).pathExtension.caseInsensitiveCompare(value) == .orderedSame
            case .minimumBytes, .maximumBytes:
                guard let bytes = directorySize.bytes ?? item.byteCount.flatMap(UInt64.init(exactly:)),
                      let threshold = UInt64(value) else { return false }
                return condition.kind == .minimumBytes ? bytes >= threshold : bytes <= threshold
            case .recentDays, .olderDays:
                guard let modified = item.modifiedAt, let days = Double(value) else { return false }
                let age = now.timeIntervalSince(modified)
                return condition.kind == .recentDays ? (0...days * 86_400).contains(age) : age > days * 86_400
            case .tag: return tags.contains(value) || item.tagIDs?.contains(value) == true
            case .empty:
                guard item.kind == .directory else { return false }
                if listedAsEmpty { return true }
                guard case let .measured(size) = directorySize else { return false }
                return size.fileCount == 0 && size.directoryCount == 0 && size.logicalBytes == 0
            case .readOnly:
                guard let resource = item.resource, resource.hasCapabilities else { return false }
                return resource.capabilities.read && !resource.capabilities.write
            case .symlink: return item.resource?.address.local.kind == .symlink
            case .gitClean: return git == .clean
            case .gitDirty: return git == .dirty
            }
        }
    }

    func resolve(_ facts: Facts, selected: Bool = false, focused: Bool = false,
                 warning: Bool = false) -> RowStyle {
        guard !selected, !focused, !warning else { return RowStyle() }
        if case .unreadable = facts.directorySize { return RowStyle() }
        var result = RowStyle()
        for rule in rules where rule.includes(facts.item) {
            if rule.conditions.allSatisfy(facts.matches) { result.apply(rule.style) }
        }
        if facts.item.kind != .directory { result.folder = nil }
        return result
    }
}

private extension FormattingRule {
    func includes(_ item: BrowserItem) -> Bool {
        // Match the resource's actual parent, even in a flattened or virtual listing.
        guard scope == .directory else { return true }
        guard let path = item.resource?.address.local.path else { return false }
        return path.starts(with: (target == "/" ? "/" : target + "/").utf8)
    }
}

extension EnvironmentValues {
    @Entry var rowFormatting = BrowserRowFormatting()
}

/// Register only rendered folders. The existing Git client coalesces duplicate
/// locations and caps batch size. Disabled rules issue no requests.
struct BrowserFormattingScope: ViewModifier {
    let browser: BrowserState
    @Environment(SpaceSwitcher.self) private var spaces: SpaceSwitcher?
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var git = SidebarGitBadges()

    private struct Target: Equatable {
        let client: ObjectIdentifier?
        let folders: [UUID: BrowserLocation]
    }

    func body(content: Content) -> some View {
        let formatting = BrowserRowFormatting(profile: SettingsStore.shared.active,
                                              space: spaces?.session.space.id,
                                              highContrast: contrast == .increased)
        let localFiles = formatting.needsGit && phase == .active ? browser.localFiles : nil
        content
            .environment(\.rowFormatting, formatting)
            .environment(git)
            .task(id: Target(client: localFiles.map(ObjectIdentifier.init), folders: git.visible)) {
                guard let localFiles, !git.visible.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(180))
                while !Task.isCancelled {
                    await git.refresh(using: localFiles)
                    try? await Task.sleep(for: .seconds(4))
                }
            }
    }
}

struct FormattedBrowserRow<Content: View>: View {
    let item: BrowserItem
    let browser: BrowserState
    var registersGit = true
    @ViewBuilder var content: (RowStyle) -> Content
    @Environment(\.rowFormatting) private var formatting
    @Environment(SidebarGitBadges.self) private var git
    @Environment(TagSession.self) private var tags: TagSession?
    @State private var registration = UUID()

    var body: some View {
        if formatting.isEmpty {
            content(RowStyle())
        } else {
            let folder = registersGit ? formatting.gitFolder(for: item) : nil
            let style = resolved()
            content(style)
                .opacity(style.opacity == .reduced ? 0.75 : style.opacity == .medium ? 0.9 : 1)
                .background(style.background?.color.opacity(0.12) ?? .clear, in: RoundedRectangle(cornerRadius: 4))
                .onAppear { if let folder { git.visible[registration] = folder } }
                .onChange(of: folder) { git.visible[registration] = folder }
                .onDisappear { if folder != nil { git.visible[registration] = nil } }
        }
    }

    private func resolved() -> RowStyle {
        formatting.style(for: item, in: browser, tags: tags, git: git)
    }
}

extension BrowserRowFormatting {
    @MainActor
    func style(for item: BrowserItem, in browser: BrowserState, tags: TagSession?, git: SidebarGitBadges) -> RowStyle {
        let location = item.destination
        let labels = needsTags ? tags?.repository.tags(for: TagSession.itemKey(for: item)).map(\.name) : nil
        let facts = BrowserRowFormatting.Facts(
            item: item, directorySize: location.map { browser.directorySizes[$0] } ?? .unmeasured,
            listedAsEmpty: browser.flatOptions?.mode == .empty, tags: labels ?? [],
            git: needsGit ? location.flatMap { git[$0] } : nil
        )
        return resolve(facts, selected: browser.isSelected(item.id), focused: browser.focusedID == item.id,
                       warning: browser.listing.warning != nil || browser.failedLocation != nil)
    }
}

extension RowStyle.Tint {
    var color: Color {
        switch self {
        case .blue: .blue
        case .purple: .purple
        case .green: .green
        case .brown: .brown
        case .pink: .pink
        }
    }
}

extension RowStyle {
    func icon(for item: BrowserItem) -> String {
        guard item.kind == .directory, let folder else { return item.kind.systemImage }
        switch folder {
        case .filled: return "folder.fill"
        case .shared: return "folder.badge.person.crop"
        case .circled: return "folder.circle"
        }
    }

    func title(_ text: Text) -> Text {
        let colored = name.map { text.foregroundStyle($0.color) } ?? text
        switch face {
        case .bold: return colored.bold()
        case .italic: return colored.italic()
        case .monospaced: return colored.monospaced()
        case nil: return colored
        }
    }

    @ViewBuilder
    func badgeImage(for item: BrowserItem) -> some View {
        if let badge {
            let title = switch badge {
            case .star: "星标"
            case .heart: "喜爱"
            case .flag: "旗标"
            }
            Image(systemName: badge.rawValue + ".fill")
                .font(.caption)
                .foregroundStyle(name?.color ?? .primary)
                .accessibilityLabel("条件格式 · " + title)
                .accessibilityIdentifier("formatBadge." + item.name)
                .help("条件格式 · " + title)
        }
    }
}

extension Text {
    func formatTint(_ tint: RowStyle.Tint?) -> Text {
        tint.map { foregroundStyle($0.color) } ?? self
    }
}
