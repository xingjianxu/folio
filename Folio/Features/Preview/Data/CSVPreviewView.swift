#if os(macOS)
import SwiftUI

struct CSVPreviewView: View {
    let text: PreviewText
    let reference: SavedResource
    let localFiles: LocalDirectorySource

    @State private var showSource = false
    @State private var result: Result<CSVPreview, CSVPreview.Failure>?
    @State private var query = ""
    @State private var header = true
    @State private var sort: CSVPreview.Sort?
    @State private var displayed: (TableOptions, [CSVPreview.Record])?

    private struct TableOptions: Equatable {
        let header: Bool
        let query: String
        let sort: CSVPreview.Sort?
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("预览方式", selection: $showSource) {
                Text("表格").tag(false)
                Text("源码").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .fixedSize()
            .padding(6)
            if showSource {
                SourcePreviewView(text: text, reference: reference, localFiles: localFiles)
            } else {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            let parsed = await Self.parse(text)
            if !Task.isCancelled { result = parsed }
        }
    }

    @concurrent private static func parse(_ text: PreviewText) async -> Result<CSVPreview, CSVPreview.Failure> {
        do { return .success(try CSVPreview(text)) }
        catch { return .failure(error) }
    }

    @ViewBuilder
    private var content: some View {
        switch result {
        case .success(let preview):
            if preview.records.isEmpty {
                Text("空文件").foregroundStyle(.secondary)
            } else {
                table(preview)
            }
        case .failure(let error):
            Text(error.rawValue)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(8)
                .accessibilityIdentifier("csvFailure")
        case nil:
            ProgressView().controlSize(.small)
        }
    }

    private func table(_ preview: CSVPreview) -> some View {
        let options = TableOptions(header: header, query: query, sort: sort)
        let rows = displayed?.1 ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("过滤行", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("csvFilter")
                if !query.isEmpty {
                    Button("清除过滤", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("csvClear")
                }
                Toggle("首行为列名", isOn: $header)
                    .fixedSize()
                    .accessibilityIdentifier("csvHeader")
                Text("\(rows.count) 行").foregroundStyle(.secondary).fixedSize()
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            Divider()
            GeometryReader { geometry in
                let width = max(120, geometry.size.width / CGFloat(preview.columnCount))
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            ForEach(rows) { row in
                                HStack(alignment: .top, spacing: 0) {
                                    ForEach(0..<preview.columnCount, id: \.self) { index in
                                        Text(verbatim: row[index])
                                            .textSelection(.enabled)
                                            .lineLimit(4)
                                            .padding(.horizontal, 8)
                                            .frame(width: width, alignment: .leading)
                                            .help(row[index])
                                            .accessibilityIdentifier("csvCell.\(row.id).\(index)")
                                    }
                                }
                                .padding(.vertical, 4)
                                .overlay(alignment: .bottom) { Divider() }
                            }
                            if displayed?.0 == options && rows.isEmpty && !query.isEmpty {
                                Text("没有匹配的行").foregroundStyle(.secondary).padding(8)
                                    .accessibilityIdentifier("csvEmpty")
                            }
                        } header: {
                            HStack(spacing: 0) {
                                ForEach(0..<preview.columnCount, id: \.self) { index in
                                    column(index, title: header ? preview.records[0][index] : "")
                                        .frame(width: width)
                                }
                            }
                            .background(.background)
                            .overlay(alignment: .bottom) { Divider() }
                        }
                    }
                    .font(.callout)
                }
            }
            if preview.clippedRows || preview.clippedColumns {
                HStack {
                    if preview.clippedRows { Text("仅显示前 \(preview.records.count) 条完整记录") }
                    if preview.clippedColumns { Text("仅显示前 \(preview.columnCount) 列") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .task(id: options) {
            let rows = await Self.rows(preview, options: options)
            if !Task.isCancelled { displayed = (options, rows) }
        }
    }

    @concurrent
    private static func rows(_ preview: CSVPreview, options: TableOptions) async -> [CSVPreview.Record] {
        preview.rows(header: options.header, query: options.query, sort: options.sort)
    }

    private func column(_ index: Int, title: String) -> some View {
        Button {
            if let sort, sort.column == index {
                self.sort = sort.ascending ? CSVPreview.Sort(column: index, ascending: false) : nil
            } else {
                sort = CSVPreview.Sort(column: index)
            }
        } label: {
            HStack {
                Text(verbatim: title.isEmpty ? "列 \(index + 1)" : title)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let sort, sort.column == index {
                    Image(systemName: sort.ascending ? "chevron.up" : "chevron.down")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) { Divider() }
        .help("点按切换升序、降序或原始顺序")
        .accessibilityIdentifier("csvColumn.\(index)")
    }
}
#endif
