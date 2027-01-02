import SwiftUI

struct BrowserGraphView: View {
    let browser: BrowserState
    let items: [BrowserItem]
    var search: SearchResultDisplay?
    var didLocate: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            if let context = browser.localFiles?.context {
                let source = context.source
                let project = search == nil ? browser.inspectorProjectScope : nil
                let resources = items.compactMap(\.resource).filter { BrowserGraph.readable($0, source: source) }
                let selection = LiveInspectorAttributes.Selection(
                    contextID: ObjectIdentifier(context), resources: resources, projectScope: project
                )
                let reader = BrowserGraphReader(context: context, source: source, project: project)
                GraphExplorer(browser: browser, reader: reader, items: items, resources: resources,
                              search: search, didLocate: didLocate, returnToList: returnToList)
                    .id(selection)
            } else {
                ContentUnavailableView("请先选择本机文件", systemImage: "folder.badge.questionmark")
                Button("返回列表", action: returnToList).padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func returnToList() {
        if let search { search.viewKind = .list } else { browser.viewKind = .list }
    }
}

private struct GraphExplorer: View {
    typealias Key = BrowserGraph.Key
    typealias Origin = BrowserGraphReader.Origin

    let browser: BrowserState
    let reader: BrowserGraphReader
    let items: [BrowserItem]
    let resources: [FolioResource]
    let search: SearchResultDisplay?
    let didLocate: (() -> Void)?
    let returnToList: () -> Void
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @State private var root: Origin?
    @State private var trail: [Key] = []
    @State private var graph: BrowserGraph?
    @State private var failure = false
    @State private var attempt = UUID()
    @State private var reveal: Key?

    private var collection: Key? {
        guard case let .collectionMember(id) = reader.project else { return nil }
        return Key(identifier: "collection:" + id)
    }

    private var initial: Origin? {
        if search == nil, let focused = browser.focusedID,
           let resource = items.first(where: { $0.id == focused })?.resource, resources.contains(resource) {
            return .row(resource)
        }
        if let collection { return .target(collection) }
        return resources.first.map(Origin.row)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("上一步", systemImage: "chevron.backward") {
                    trail.removeLast()
                    refresh()
                }
                .labelStyle(.iconOnly).disabled(trail.isEmpty)
                .accessibilityIdentifier("graphBack")
                Menu("起点") {
                    if let collection {
                        Button("当前集合") { start(.target(collection)) }
                        Divider()
                    }
                    ForEach(resources, id: \.id) { resource in
                        Button(resource.displayName) { start(.row(resource)) }
                    }
                }
                .fixedSize().disabled(initial == nil)
                .accessibilityIdentifier("graphRoot")
                if let graph {
                    let count = graph.edges.values.reduce(0) { $0 + $1.count }
                    Text("\(1 + graph.neighbors.count) 个节点 · \(count) 条关联")
                        .accessibilityIdentifier("graphSummary")
                }
                Spacer(minLength: 0)
                Button("刷新", systemImage: "arrow.clockwise", action: refresh)
                    .labelStyle(.iconOnly).accessibilityIdentifier("graphRefresh")
                Button("返回列表", systemImage: "list.bullet", action: returnToList)
                    .accessibilityIdentifier("graphList")
            }
            .controlSize(.small).lineLimit(1).font(.callout).padding(6).background(.bar)
            Divider()
            if let graph {
                if graph.truncated {
                    Text("仅显示前 128 条反向引用中可见的关联").font(.caption)
                }
                diagram(graph)
            } else if failure {
                ContentUnavailableView("关联目标不可用", systemImage: "exclamationmark.circle",
                                       description: Text("请刷新或选择其他起点。"))
            } else if initial == nil {
                ContentUnavailableView("没有可查看的项目", systemImage: "link")
            } else {
                ProgressView("正在读取关联…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .disabled(reveal != nil)
        .task(id: attempt) {
            if root == nil { root = initial }
            guard let origin = trail.last.map(Origin.target) ?? root else { return }
            do {
                graph = try await reader.load(origin)
            } catch {
                if !Task.isCancelled { failure = true }
            }
        }
        .task(id: reveal) {
            guard let reveal else { return }
            await locate(reveal)
        }
    }

    private func start(_ origin: Origin) {
        trail = []
        root = origin
        if search == nil, case let .row(resource) = origin,
           let id = items.first(where: { $0.resource?.id == resource.id })?.id {
            if let pane = layout?.pane(showing: browser) { layout?.activate(pane) }
            if browser.selectionMode.separatesFocus { browser.focusRow(id) }
            else { browser.select([id], focus: id) }
        }
        refresh()
    }

    private func refresh() {
        graph = nil
        failure = false
        attempt = UUID()
    }

    private func expand(_ id: Key) {
        guard let graph else { return }
        // The root stays a row until first expansion, when its Folio ID is known.
        if trail.isEmpty { root = .target(graph.center.id) }
        if root == .target(id) {
            trail = []
        } else if let index = trail.firstIndex(of: id) {
            trail.removeSubrange((index + 1)...)
        } else {
            trail.append(id)
        }
        refresh()
    }

    private func locate(_ id: Key) async {
        defer { reveal = nil }
        do {
            let targetResource: FolioResource?
            if let untracked = graph?.untrackedCenter, id == graph?.center.id {
                let reference = FolioActionSource.with { $0.id = untracked.id; $0.address = untracked.address }
                targetResource = try await reader.context.information.resource(reference)
            } else if id.kind == .file {
                targetResource = try await reader.resolve(id).resource
            } else {
                _ = try await reader.resolve(id)
                targetResource = nil
            }
            guard let context = browser.localFiles?.context,
                  ObjectIdentifier(context) == ObjectIdentifier(reader.context),
                  browser.requestID == nil else { throw InspectorFailure.unavailable }
            let opened = targetResource.map { browser.locateRelationTarget($0) } ?? browser.openCollection(id: id.id)
            guard opened else { throw InspectorFailure.unavailable }
            browser.viewKind = .list
            didLocate?()
        } catch {
            guard !Task.isCancelled else { return }
            graph = nil
            failure = true
        }
    }

    private func diagram(_ graph: BrowserGraph) -> some View {
        ScrollView([.horizontal, .vertical]) {
            HStack(alignment: .top, spacing: 0) {
                VStack {
                    card(graph.center, center: true)
                    ForEach(graph.edges[graph.center.id] ?? [], id: \.self) { edge in
                        Label(title(edge), systemImage: "arrow.uturn.backward.circle")
                            .font(.caption)
                    }
                }
                if graph.edges.isEmpty {
                    Text("暂无可见关联").foregroundStyle(.secondary).padding(12)
                }
                VStack(spacing: 0) {
                    ForEach(graph.neighbors) { node in
                        let edges = graph.edges[node.id] ?? []
                        HStack(spacing: 0) {
                            VStack(spacing: 6) {
                                ForEach(edges, id: \.self) { edge in
                                    arrow(edge, outgoing: edge.from == graph.center.id)
                                }
                            }
                            .frame(minHeight: 44)
                            card(node, center: false)
                        }
                        .padding(.bottom, 16)
                        .padding(.leading, 26)
                        .background {
                            branches(count: edges.count, first: node == graph.neighbors.first,
                                     last: node == graph.neighbors.last)
                        }
                    }
                }
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func branches(count: Int, first: Bool, last: Bool) -> some View {
        GeometryReader { bounds in
            Path { path in
                // Every 20 pt label has a 6 pt gap to the next. Connect each
                // arrow separately, including reciprocal edges on one node.
                let mid = (bounds.size.height - 16) / 2
                let spread = CGFloat(count - 1) * 13
                if first {
                    path.move(to: CGPoint(x: 0, y: 22))
                    path.addLine(to: CGPoint(x: 13, y: 22))
                }
                path.move(to: CGPoint(x: 13, y: first ? min(22, mid - spread) : 0))
                path.addLine(to: CGPoint(x: 13, y: last ? mid + spread : bounds.size.height))
                for index in 0..<count {
                    let y = mid - spread + CGFloat(index) * 26
                    path.move(to: CGPoint(x: 13, y: y))
                    path.addLine(to: CGPoint(x: 26, y: y))
                }
            }
            .stroke(.secondary, lineWidth: 1)
        }
    }

    private func title(_ edge: BrowserGraph.Edge) -> String {
        edge.scope == .global ? edge.label : "项目 · " + edge.label
    }

    private func arrow(_ edge: BrowserGraph.Edge, outgoing: Bool) -> some View {
        HStack(spacing: 0) {
            if !outgoing { Image(systemName: "arrowtriangle.left.fill").imageScale(.small) }
            Rectangle().frame(height: 1)
            Text(verbatim: title(edge)).lineLimit(1).padding(.horizontal, 4).frame(maxWidth: 90).layoutPriority(1)
            Rectangle().frame(height: 1)
            if outgoing { Image(systemName: "arrowtriangle.right.fill").imageScale(.small) }
        }
        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
        .frame(width: 120, height: 20)
        .help(title(edge))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((outgoing ? "指向 " : "来自 ") + title(edge))
    }

    private func card(_ node: BrowserGraph.Node, center: Bool) -> some View {
        HStack(spacing: 4) {
            let symbol = node.id.kind == .collection ? "square.stack" : "doc"
            if center {
                Label(node.name, systemImage: symbol).fontWeight(.semibold)
                    .accessibilityIdentifier("graphCenter." + node.name)
            } else {
                Button(node.name, systemImage: symbol) { expand(node.id) }
                    .buttonStyle(.plain).foregroundStyle(.tint)
                    .accessibilityIdentifier("graphExpand." + node.name)
                    .help("展开 " + node.name)
            }
            Spacer(minLength: 0)
            Button("前往原位置", systemImage: "arrow.up.forward.app") { reveal = node.id }
                .buttonStyle(.borderless).labelStyle(.iconOnly).help("前往原位置")
                .accessibilityIdentifier("graphReveal." + node.name)
        }
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 10).frame(width: 150, height: 44)
        .background(Color.accentColor.opacity(center ? 0.12 : 0.035), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(.quaternary) }
        .help(node.name)
    }
}
