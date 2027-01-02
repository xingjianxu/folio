#if os(macOS)
import SwiftUI

struct SQLitePreviewView: View {
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    @State private var snapshot = SQLitePreview.Snapshot()
    @State private var selection = SQLitePreview()
    @State private var version = Data()
    @State private var tables: [String] = []
    @State private var result: SQLitePreviewPage?
    @State private var error: String?
    @State private var schema = false

    var body: some View {
        let request = selection
        VStack(spacing: 0) {
            if tables.indices.contains(selection.table) {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(tables.indices, id: \.self) { index in
                            Button(tables[index]) { selection = SQLitePreview(table: index) }
                        }
                    } label: {
                        Label(tables[selection.table], systemImage: "tablecells")
                            .lineLimit(1)
                    }
                    .accessibilityIdentifier("sqliteTables")
                    Picker("SQLite", selection: $schema) {
                        Text("数据").tag(false)
                        Text("结构").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                .controlSize(.small)
                .padding(6)
                Divider()
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("sqliteFailure")
            } else if let result {
                if tables.isEmpty {
                    Text("没有可预览的普通表").foregroundStyle(.secondary)
                        .frame(maxHeight: .infinity)
                } else if schema {
                    grid(["字段", "声明类型", "主键顺序", "非空"], rows: result.columns.map {
                        [$0.name, $0.declaredType.isEmpty ? "—" : $0.declaredType,
                         $0.primaryKey == 0 ? "—" : String($0.primaryKey), $0.notNull ? "是" : "—"]
                    })
                } else {
                    grid(result.columns.map(\.name), rows: result.rows.map(\.values))
                    Divider()
                    HStack {
                        Button("上一页", systemImage: "chevron.left") { selection.page -= 1 }
                            .disabled(selection.page == 0)
                            .accessibilityIdentifier("sqlitePrevious")
                        Text("第 \(selection.page + 1) 页 · \(result.rows.count) 行")
                            .monospacedDigit()
                            .accessibilityIdentifier("sqlitePage")
                        Button("下一页", systemImage: "chevron.right") { selection.page += 1 }
                            .disabled(!result.hasNext)
                            .accessibilityIdentifier("sqliteNext")
                    }
                    .labelStyle(.iconOnly)
                    .controlSize(.small)
                    .padding(.vertical, 4)
                }
                if result.limited { Text("已达表、字段或行数预览上限").foregroundStyle(.secondary) }
                if result.checkpointOnly { Text("仅显示已写入主文件的数据，不含 WAL").foregroundStyle(.secondary) }
            } else {
                ProgressView("正在读取 SQLite…").controlSize(.small)
                    .frame(maxHeight: .infinity)
            }
        }
        .font(.callout)
        .task(id: request) {
            result = nil
            error = nil
            do {
                let response = try await request.load(reference, version: version, using: localFiles, cache: snapshot)
                guard request == selection, !Task.isCancelled else { return }
                version = response.version
                tables = response.tables
                result = response
            } catch {
                if !Task.isCancelled, request == selection { self.error = SQLitePreview.message(for: error) }
            }
        }
    }

    private func grid(_ names: [String], rows: [[String]]) -> some View {
        GeometryReader { geometry in
            let width = max(108, geometry.size.width / CGFloat(max(1, names.count)))
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(rows.indices, id: \.self) { index in
                            line(rows[index], width: width, row: index)
                        }
                        if rows.isEmpty { Text("空表").foregroundStyle(.secondary).padding(8) }
                    } header: {
                        line(names, width: width, row: -1).fontWeight(.medium).background(.background)
                    }
                }
            }
            .id(schema)
        }
    }

    private func line(_ values: [String], width: CGFloat, row: Int) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(values.indices, id: \.self) { column in
                Text(verbatim: values[column])
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 8)
                    .frame(width: width, alignment: .leading)
                    .help(values[column])
                    .accessibilityIdentifier("sqliteCell.\(row).\(column)")
            }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Divider() }
    }
}
#endif
