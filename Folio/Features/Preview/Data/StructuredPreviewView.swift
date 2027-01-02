#if os(macOS)
import SwiftUI

struct StructuredPreviewView: View {
    let text: PreviewText
    let reference: SavedResource
    let localFiles: LocalDirectorySource

    private enum Mode { case tree, formatted, source }
    @State private var mode = Mode.tree
    @State private var result: Result<StructuredPreview, StructuredPreview.Failure>?
    @State private var query = ""
    @State private var expanded: Set<Int> = [0]
    @State private var collapsed: Set<Int> = []
    @State private var listing: SourceListing?
    @State private var displayed: (TreeOptions, StructuredPreview.Rows)?

    private struct TreeOptions: Equatable {
        let expanded: Set<Int>
        let query: String
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("预览方式", selection: $mode) {
                Text("结构").tag(Mode.tree)
                if case .success = result { Text("格式化").tag(Mode.formatted) }
                Text("源码").tag(Mode.source)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .fixedSize()
            .padding(6)
            if mode == .source {
                SourcePreviewView(text: text, reference: reference, localFiles: localFiles)
            } else {
                switch result {
                case .success(let preview):
                    if mode == .tree {
                        tree(preview)
                    } else if let listing {
                        ReadOnlyPreviewText(listing: listing, collapsed: $collapsed)
                        if listing.clipped { Text("仅前 4096 行").font(.caption) }
                    } else {
                        ProgressView().controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .task {
                                let formatted = await Self.format(preview)
                                if !Task.isCancelled { listing = formatted }
                            }
                    }
                case .failure(let failure):
                    VStack(spacing: 8) {
                        Text(failure.message)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("structureFailure")
                        Button("查看源码") { mode = .source }
                            .controlSize(.small)
                            .accessibilityIdentifier("structureShowSource")
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case nil:
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task {
            let parsed = await Self.parse(text)
            if !Task.isCancelled { result = parsed }
        }
    }

    @concurrent private static func parse(_ text: PreviewText) async -> Result<StructuredPreview, StructuredPreview.Failure> {
        do { return .success(try StructuredPreview(text)) }
        catch { return .failure(error) }
    }

    @concurrent
    private static func format(_ preview: StructuredPreview) async -> SourceListing { preview.formatted }

    @concurrent
    private static func rows(_ preview: StructuredPreview, options: TreeOptions) async -> StructuredPreview.Rows {
        preview.rows(expanded: options.expanded, query: options.query)
    }

    private func tree(_ preview: StructuredPreview) -> some View {
        let options = TreeOptions(expanded: expanded, query: query)
        let rows = displayed?.1
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("搜索键或值", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("structureSearch")
                if !query.isEmpty {
                    Text("\(rows?.matches.count ?? 0) 项").foregroundStyle(.secondary).fixedSize()
                    Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("structureClear")
                } else {
                    Button(expanded.isEmpty ? "全部展开" : "全部折叠") {
                        expanded = expanded.isEmpty ? Set(preview.nodes.filter(\.hasChildren).map(\.id)) : []
                    }
                    .disabled(!preview.nodes[0].hasChildren)
                    .accessibilityIdentifier("structureToggleAll")
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            Divider()
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(rows?.visible ?? []) { node in
                        row(node, match: rows?.matches.contains(node.id) == true)
                    }
                    if displayed?.0 == options && rows?.visible.isEmpty == true {
                        Text("没有匹配的节点").foregroundStyle(.secondary)
                            .accessibilityIdentifier("structureEmpty")
                    }
                }
                .padding(8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .task(id: options) {
            let rows = await Self.rows(preview, options: options)
            if !Task.isCancelled { displayed = (options, rows) }
        }
    }

    private func row(_ node: StructuredPreview.Node, match: Bool) -> some View {
        HStack(spacing: 4) {
            if node.hasChildren {
                let open = !query.isEmpty || expanded.contains(node.id)
                Button {
                    if !expanded.insert(node.id).inserted { expanded.remove(node.id) }
                } label: {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.caption.bold())
                        .frame(width: 16, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!query.isEmpty)
                .accessibilityLabel((open ? "折叠 " : "展开 ") + node.key)
                .accessibilityIdentifier("structureBranch.\(node.id)")
            } else {
                Color.clear.frame(width: 16, height: 20)
            }
            Text(verbatim: node.key.isEmpty ? "\"\"" : node.key)
                .fontWeight(.medium)
                .textSelection(.enabled)
                .accessibilityIdentifier("structureKey.\(node.id)")
            Text(verbatim: node.value)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityIdentifier("structureValue.\(node.id)")
        }
        .fixedSize()
        .font(.system(.callout, design: .monospaced))
        .background(match ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .padding(.leading, CGFloat(node.depth) * 16)
    }
}
#endif
