import SwiftUI

@MainActor
struct SearchPresentation: Identifiable {
    let id = UUID()
    let browser: BrowserState
    let source: FolioSourceKey
    let service: LocalFullSearch
    let path: Data?
    let term: String
    var savedSearch: SavedSearch?
    var initialView: NamedFileView?

    init?(browser: BrowserState, term: String) {
        guard let context = browser.localFiles?.context else {
            return nil
        }
        self.browser = browser
        self.source = browser.currentLocation?.fileLocation?.source ?? context.source
        service = LocalFullSearch(context: context)
        let current = browser.currentLocation?.fileLocation ?? context.initialLocation
        path = !current.address.local.path.isEmpty ? current.address.local.path : nil
        self.term = term
    }
}

struct SearchSheet: View {
    let presentation: SearchPresentation
    let workspaceID: UUID
    let openCollection: (String) -> Void
    @State private var session: SearchSession
    @State private var display = SearchResultDisplay(source: nil)
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searching: Bool
    @State private var showsLocations = false
    @State private var showsConditions = false
    private let views = SavedViewStore.shared
    @State private var showsSaveSearch = false
    @State private var confirmsRemoval = false
    @State private var searchName = ""
    @State private var showsSave = false
    @State private var saving = false
    @State private var collectionName = ""
    @State private var saveError: String?

    init(presentation: SearchPresentation, workspaceID: UUID, openCollection: @escaping (String) -> Void) {
        self.presentation = presentation
        self.workspaceID = workspaceID
        self.openCollection = openCollection
        var draft = SearchDraft()
        draft.text = presentation.term
        draft.target = .name
        if presentation.path == nil { draft.scope = .indexedSource }
        _session = State(initialValue: SearchSession(
            draft: draft, source: presentation.source, currentPath: presentation.path,
            stream: presentation.service.stream
        ))
    }

    private var online: Bool { presentation.service.isOnline(presentation.source) }

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("完整搜索", systemImage: "magnifyingglass").font(.headline)
                Spacer()
                savedSearchMenu
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("closeFullSearch")
                    .disabled(saving)
            }
            HStack {
                TextField("搜索词", text: $session.draft.text)
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .accessibilityIdentifier("fullSearchQuery")
                Picker("字段", selection: $session.draft.target) {
                    ForEach(SearchTextTarget.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                .accessibilityIdentifier("fullSearchTarget")
            }
            if session.draft.target.patternsApply {
                HStack {
                    Picker("名称与路径匹配", selection: $session.draft.pattern) {
                        ForEach(SearchPattern.allCases) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    Toggle("区分大小写", isOn: $session.draft.caseSensitive)
                }
            }

            locations(draft: $session.draft)
            HStack {
                Button(showsLocations ? "收起排除路径" : "排除路径", systemImage: "folder.badge.minus") {
                    showsLocations.toggle()
                }
                Button(showsConditions ? "收起组合条件" : "组合条件", systemImage: "line.3.horizontal.decrease.circle") {
                    showsConditions.toggle()
                }
                .accessibilityIdentifier("fullSearchConditions")
                if !session.draft.groups.isEmpty {
                    Text("\(session.draft.groups.count) 组").font(.caption).foregroundStyle(.secondary)
                }
            }
            if showsLocations || showsConditions || session.draft.scope == .locations {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if session.draft.scope == .locations {
                            pathInput("包含的文件夹", text: $session.draft.includedPaths, id: "fullSearchIncluded")
                        }
                        if showsLocations {
                            pathInput("排除的文件夹", text: $session.draft.excludedPaths, id: "fullSearchExcluded")
                        }
                        if showsConditions { SearchConditionsEditor(draft: $session.draft) }
                    }
                    .padding(.trailing, 6)
                }
                .frame(minHeight: 65, maxHeight: 102)
            }
            Divider()
            HStack {
                searchStatus
                if session.viewSource == nil {
                    Menu { BrowserArrangementMenu(target: display) } label: {
                        Label("文件视图", systemImage: "rectangle.stack").labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityIdentifier("searchViewMenu")
                }
            }
            if let source = session.viewSource {
                SavedSearchResults(source: source, hits: session.hits,
                                   initialView: session.savedSearch?.id == presentation.savedSearch?.id ? presentation.initialView : nil,
                                   content: resultList)
                    .id(source)
            } else {
                resultList(session.hits, display)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 620, height: 510)
        .interactiveDismissDisabled(saving)
        .onAppear {
            if let search = presentation.savedSearch {
                do {
                    guard views.searches(for: presentation.source).contains(search) else {
                        throw SavedViewStore.Problem.invalidSource
                    }
                    if let view = presentation.initialView,
                       !views.namedViews(for: .search(search.id)).contains(view) {
                        throw SavedViewStore.Problem.invalidSource
                    }
                    try session.open(search)
                    showsConditions = !search.draft.groups.isEmpty
                    showsLocations = !search.draft.excludedPaths.isEmpty
                } catch {
                    saveError = error.localizedDescription
                    return
                }
            }
            session.start(available: online)
            searching = true
        }
        .onChange(of: session.draft) { display.temporaryCanvas = FileCanvas() }
        .onChange(of: online) { _, isOnline in session.availabilityChanged(available: isOnline) }
        .onDisappear { session.stop() }
        .alert("移除此搜索位置？", isPresented: $confirmsRemoval) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                do { try session.removeSavedSearch(from: views) }
                catch { saveError = error.localizedDescription }
            }
        } message: {
            Text("同时移除它的视图配置，搜索到的文件会保留。")
        }
        .alert("保存搜索位置", isPresented: $showsSaveSearch) {
            TextField("搜索位置名称", text: $searchName)
            Button("取消", role: .cancel) {}
            Button("保存", action: saveSearch)
                .disabled(searchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("保存搜索条件和范围。打开时重新搜索当前来源。")
        }
        .alert("保存为智能集合", isPresented: $showsSave) {
            TextField("集合名称", text: $collectionName)
                .accessibilityIdentifier("searchCollectionName")
            Button("取消", role: .cancel) {}
            Button("保存", action: save).disabled(collectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("在当前工作空间创建集合。规则匹配资料库已登记的文件。")
        }
        .alert("搜索", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("好", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private var savedSearchMenu: some View {
        let searches = views.searches(for: session.source)
        let active = searches.first { session.viewSource == .search($0.id) }
        return Menu {
            Button("保存搜索位置…") {
                searchName = session.draft.term
                showsSaveSearch = true
            }
            .disabled(session.phase != .complete || !online)
            if !searches.isEmpty {
                Divider()
                ForEach(searches) { search in
                    Button(search.name) {
                        do {
                            try session.open(search)
                            showsConditions = !search.draft.groups.isEmpty
                            showsLocations = !search.draft.excludedPaths.isEmpty
                        } catch {
                            saveError = error.localizedDescription
                        }
                    }
                }
            }
            if active != nil {
                Divider()
                Button("移除此搜索位置…", role: .destructive) { confirmsRemoval = true }
            }
        } label: {
            Label(active?.name ?? "已存搜索", systemImage: "bookmark")
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 190)
        .disabled(saving)
        .accessibilityIdentifier("savedSearchMenu")
    }

    private func saveSearch() {
        do {
            let copyCanvas = session.viewSource == nil && display.viewKind == .canvas
            try session.save(name: searchName, in: views)
            if copyCanvas, let source = session.viewSource {
                try views.editCanvas(for: source, viewID: nil) { $0 = display.temporaryCanvas }
            }
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func locations(draft: Binding<SearchDraft>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("范围", selection: draft.scope) {
                    ForEach(SearchScopeChoice.allCases.filter {
                        $0 != .currentFolder || session.currentPath != nil
                    }) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("fullSearchScope")
                if session.draft.scope == .currentFolder, let path = session.currentPath {
                    Text(String(decoding: path, as: UTF8.self))
                        .font(.caption)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            if session.draft.scope != .indexedSource {
                Toggle("遍历未索引位置", isOn: draft.traverse)
                    .accessibilityIdentifier("fullSearchTraverse")
                if session.draft.traverse {
                    Text("即时遍历可查名称、路径、基础属性及现有 Folio 元数据。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func pathInput(_ label: String, text: Binding<String>, id: String) -> some View {
        TextField(label + "，每行一个绝对路径", text: text, axis: .vertical)
            .lineLimit(2...3)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier(id)
    }

    private var searchStatus: some View {
        HStack(alignment: .firstTextBaseline) {
            let icon = switch session.phase {
            case .offline: "bolt.slash"
            case .failed: "exclamationmark.circle"
            default: "magnifyingglass"
            }
            Label(statusText, systemImage: icon)
                .accessibilityIdentifier("fullSearchStatus")
            Spacer()
            if session.phase == .running {
                ProgressView().controlSize(.small)
                Button("停止搜索") { session.cancel() }
                    .accessibilityIdentifier("stopFullSearch")
            } else if session.phase != .editing && session.draft.hasCriteria && online {
                Button("重新搜索") { session.restart() }
                    .accessibilityIdentifier("restartFullSearch")
            }
        }
        .font(.callout)
    }

    private var statusText: String {
        let progress = session.progress
        switch session.phase {
        case .editing: return "输入搜索词或添加条件"
        case .running:
            return progress.traversing
                ? "正在遍历 · 已检查 \(progress.traversed) 项"
                : "正在搜索索引 · 已检查 \(progress.indexed) 项"
        case .complete:
            var text = "\(session.hits.count) 项结果"
            if progress.traversing { text += " · 遍历 \(progress.traversed) 项" }
            if progress.inaccessible > 0 { text += " · \(progress.inaccessible) 处无法读取，结果不完整" }
            if progress.limited { text += " · 已达结果上限" }
            return text
        case .cancelled: return "搜索已停止 · 已返回 \(session.hits.count) 项"
        case .offline: return "搜索来源已离线"
        case let .failed(message): return message
        }
    }

    private func resultList(_ hits: [SearchHit], _ display: SearchResultDisplay) -> some View {
        GeometryReader { bounds in
            if [.canvas, .map, .graph, .treemap].contains(display.viewKind) {
                let items = hits.map { hit in
                    LocalDirectorySource.item(FolioDirectoryEntry.with { $0.resource = hit.result.resource })
                }
                let reveal: (BrowserItem) -> Void = { item in
                    if let hit = hits.first(where: { $0.result.resource.id == item.resource?.id }) { locate(hit) }
                }
                Group {
                    if display.viewKind == .treemap {
                        BrowserTreemapView(browser: presentation.browser, items: items, search: display, locate: reveal)
                    } else if display.viewKind == .graph {
                        BrowserGraphView(browser: presentation.browser, items: items, search: display) { dismiss() }
                    } else if display.viewKind == .map {
                        BrowserMapView(browser: presentation.browser, items: items, search: display, locate: reveal)
                    } else {
                        BrowserCanvasView(browser: presentation.browser, items: items, search: display, locate: reveal)
                    }
                }
                .accessibilityElement(children: .contain)
            } else if display.viewKind == .timeline {
                SearchTimeline(hits: hits, browser: presentation.browser, display: display, locate: locate)
            } else if let grid = BrowserGridLayout(kind: display.viewKind, size: display.iconSize,
                                                   width: bounds.size.width) {
                if grid.masonry {
                    BrowserMasonry(grid: grid, total: hits.count, item: { index in
                        LocalDirectorySource.item(FolioDirectoryEntry.with { $0.resource = hits[index].result.resource })
                    }) { index, item, tile in
                        resultButton(hits[index]) {
                            BrowserGridLabel(item: item, title: Text(item.name), grid: grid,
                                             browser: presentation.browser, tile: tile)
                                .padding(.horizontal, 6)
                                .frame(height: tile.height)
                                .contentShape(Rectangle())
                                .help(hits[index].path)
                        }
                    }
                } else if grid.gallery {
                    SearchGallery(hits: hits, browser: presentation.browser, grid: grid, locate: locate)
                } else {
                    ScrollView {
                        LazyVGrid(columns: grid.columns, spacing: BrowserGridLayout.gap) {
                            ForEach(hits) { hit in
                                resultButton(hit) {
                                    let entry = FolioDirectoryEntry.with { $0.resource = hit.result.resource }
                                    let item = LocalDirectorySource.item(entry)
                                    BrowserGridLabel(item: item, title: Text(item.name), grid: grid,
                                                     browser: presentation.browser)
                                        .frame(height: grid.height)
                                        .contentShape(Rectangle())
                                        .help(hit.path)
                                }
                            }
                        }
                        .padding(BrowserGridLayout.inset)
                    }
                }
            } else {
                List(hits) { hit in
                    resultButton(hit) { SearchResultRow(hit: hit) }
                }
                .listStyle(.inset)
            }
        }
        .frame(minHeight: 62)
        .accessibilityIdentifier("fullSearchResults")
    }

    private func locate(_ hit: SearchHit) {
        if presentation.browser.locateReferencedResource(hit.result.resource) { dismiss() }
    }

    private func resultButton(_ hit: SearchHit, @ViewBuilder label: () -> some View) -> some View {
        Button {
            locate(hit)
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("fullSearchResult." + hit.result.resource.displayName)
        .help("在文件列表中显示")
    }

    private var footer: some View {
        let rule = Result { try session.draft.collectionRule(currentPath: session.currentPath) }
        return HStack {
            if session.draft.hasCriteria, case let .failure(error) = rule, let problem = error as? SearchProblem {
                switch problem {
                case .indexOnly, .unrepresentablePath:
                    Text(problem.localizedDescription).font(.caption).foregroundStyle(.secondary)
                default: EmptyView()
                }
            }
            Spacer()
            Button("保存为智能集合…") {
                collectionName = session.draft.term
                showsSave = true
            }
            .disabled(session.phase != .complete || !online || (try? rule.get()) == nil || saving)
            .accessibilityIdentifier("saveFullSearch")
        }
    }

    private func save() {
        let name = collectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !saving else { return }
        saving = true
        let draft = session.draft
        Task {
            defer { saving = false }
            do {
                let rule = try draft.collectionRule(currentPath: session.currentPath)
                let id = try await presentation.service.save(name: name, rule: rule,
                                                              source: presentation.source, workspaceID: workspaceID)
                openCollection(id)
                dismiss()
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}

private struct SearchConditionsEditor: View {
    @Binding var draft: SearchDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if draft.groups.count > 1 {
                Picker("组合条件组", selection: $draft.combination) {
                    ForEach(SearchCombination.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
            }
            ForEach($draft.groups) { $group in
                GroupBox {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Picker("组内条件", selection: $group.combination) {
                                ForEach(SearchCombination.allCases) { Text($0.title).tag($0) }
                            }
                            .fixedSize()
                            Spacer()
                            Button("删除条件组", systemImage: "minus.circle") {
                                let id = group.id
                                draft.groups.removeAll { $0.id == id }
                            }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("removeSearchConditionGroup")
                        }
                        ForEach($group.criteria) { $criterion in
                            HStack {
                                SearchCriterionEditor(criterion: $criterion)
                                Button("删除条件", systemImage: "minus.circle") {
                                    let id = criterion.id
                                    group.criteria.removeAll { $0.id == id }
                                }
                                .labelStyle(.iconOnly)
                                .disabled(group.criteria.count == 1)
                            }
                        }
                        Button("添加条件", systemImage: "plus") { group.criteria.append(SearchCriterion()) }
                            .disabled(group.criteria.count >= 32)
                            .buttonStyle(.borderless)
                    }
                }
            }
            Button("添加条件组", systemImage: "plus") { draft.groups.append(SearchConditionGroup()) }
                .disabled(draft.groups.count >= 16)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("addSearchConditionGroup")
        }
    }
}

private struct SearchCriterionEditor: View {
    @Binding var criterion: SearchCriterion

    var body: some View {
        Picker("字段", selection: $criterion.field) {
            ForEach(SearchField.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        if criterion.field == .kind {
            Picker("类型", selection: $criterion.kind) {
                ForEach(SearchItemKind.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
        } else if criterion.field.usesDate {
            DatePicker("日期", selection: $criterion.date, displayedComponents: .date)
                .labelsHidden()
        } else {
            if criterion.field.custom {
                TextField("字段键", text: $criterion.attributeKey)
            }
            TextField("值", text: $criterion.value)
                .accessibilityIdentifier("searchConditionValue")
            if criterion.field == .tag {
                Toggle("含子标签", isOn: $criterion.includeDescendants)
                    .fixedSize()
            }
        }
    }
}

private struct SearchResultRow: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                let resource = hit.result.resource
                Image(localResource: resource).fileIconSize()
                Text(resource.displayName).fontWeight(.medium).foregroundStyle(.primary)
                Spacer()
                Text(hit.result.origin == .traversal ? "即时遍历" : "索引 L\(hit.result.indexLevel)")
                ForEach(hit.result.matchAreas.indices, id: \.self) { index in
                    Text(areaTitle(hit.result.matchAreas[index]))
                }
            }
            Text(hit.path)
                .lineLimit(1)
                .truncationMode(.middle)
            ForEach(hit.result.snippets.indices, id: \.self) { index in
                let snippet = hit.result.snippets[index]
                let location = snippetLocation(snippet)
                if !location.isEmpty { Text(location) }
                Text(formatted(snippet))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func areaTitle(_ area: FolioSearchMatchArea) -> String {
        switch area {
        case .name: "名称"
        case .path: "路径"
        case .media: "媒体"
        case .content: "正文"
        case .ocr: "OCR"
        case .conditions: "属性条件"
        default: "匹配"
        }
    }

    private func snippetLocation(_ snippet: FolioSearchSnippet) -> String {
        var parts: [String] = []
        if snippet.fromOcr { parts.append("OCR") }
        if snippet.hasPage { parts.append("第 \(snippet.page) 页") }
        if snippet.hasParagraph { parts.append("第 \(snippet.paragraph) 段") }
        if snippet.lineStart > 0 { parts.append("第 \(snippet.lineStart) 行") }
        if snippet.hasSegmentLabel { parts.append(snippet.segmentLabel) }
        return parts.joined(separator: " · ")
    }

    private func formatted(_ snippet: FolioSearchSnippet) -> AttributedString {
        var text = AttributedString(snippet.prefixEllipsis ? "…" : "")
        for part in snippet.parts {
            var value = AttributedString(part.text)
            if part.highlighted {
                value.backgroundColor = Color.accentColor.opacity(0.25)
                value.font = .callout.bold()
            }
            text.append(value)
        }
        if snippet.suffixEllipsis { text.append(AttributedString("…")) }
        return text
    }
}
