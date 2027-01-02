#if os(macOS)
import PDFKit
import SwiftUI

struct PDFPreviewView: View {
    let reader: PDFReader
    @State private var page = 1
    @State private var thumbnails = false
    @State private var outline: PDFReader.Outline?
    @State private var search = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            navigation
            if search { searchBar }
            Divider()
            HStack(spacing: 0) {
                if thumbnails {
                    PDFThumbnails(reader: reader)
                        .frame(width: 88)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("pdfPageStrip")
                    Divider()
                }
                PDFPages(reader: reader)
            }
        }
        .controlSize(.small)
        .task {
            page = reader.pageNumber
            let changes = NotificationCenter.default.notifications(named: .PDFViewPageChanged, object: reader.view)
            for await _ in changes.map({ _ in () }) { page = reader.pageNumber }
        }
        .onDisappear { reader.resetSearch() }
    }

    private var navigation: some View {
        HStack(spacing: 6) {
            Button("页缩略图", systemImage: "sidebar.left") { thumbnails.toggle() }
                .help("页缩略图")
                .accessibilityIdentifier("pdfThumbnails")
            Button("大纲", systemImage: "list.bullet.indent") { outline = reader.outline }
                .help("大纲")
                .accessibilityIdentifier("pdfOutline")
                .popover(item: $outline) { outline in
                    if outline.rows.isEmpty {
                        Text("此 PDF 没有大纲").foregroundStyle(.secondary)
                            .padding().accessibilityIdentifier("pdfNoOutline")
                    } else {
                        ScrollView {
                            PDFOutlineRows(rows: outline.rows) { destination in
                                self.outline = nil
                                reader.view.go(to: destination)
                            }
                        }
                        .frame(width: 280, height: 220)
                    }
                }
            Spacer(minLength: 0)
            Button("上一页", systemImage: "chevron.up") { reader.go(to: page - 1) }
                .disabled(page <= 1)
                .help("上一页")
                .accessibilityIdentifier("pdfPrevious")
            Text("\(page) / \(reader.document.pageCount)")
                .monospacedDigit().fixedSize()
                .accessibilityIdentifier("pdfPage")
            Button("下一页", systemImage: "chevron.down") { reader.go(to: page + 1) }
                .disabled(page >= reader.document.pageCount)
                .help("下一页")
                .accessibilityIdentifier("pdfNext")
            Spacer(minLength: 0)
            Button("在 PDF 中查找", systemImage: "magnifyingglass") {
                search.toggle()
                if search { searchFocused = true } else { reader.resetSearch() }
            }
            .help("在 PDF 中查找")
            .accessibilityIdentifier("pdfSearch")
        }
        .labelStyle(.iconOnly)
        .padding(6)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            TextField("在 PDF 中查找", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .accessibilityIdentifier("pdfQuery")
                .onSubmit { reader.find(query) }
                .onChange(of: query) { reader.resetSearch() }
            if !reader.matches.isEmpty {
                Text("\(reader.matchIndex + 1) / \(reader.matches.count)")
                    .monospacedDigit().fixedSize()
                    .accessibilityIdentifier("pdfMatch")
            } else if reader.searching {
                ProgressView()
            } else if reader.searched {
                Text("无匹配").foregroundStyle(.secondary).fixedSize()
                    .accessibilityIdentifier("pdfNoMatch")
            }
            Button("上一个匹配", systemImage: "chevron.left") { reader.find(query, backwards: true) }
                .disabled(reader.matches.isEmpty)
                .help("上一个匹配")
                .accessibilityIdentifier("pdfPreviousMatch")
            Button("下一个匹配", systemImage: "chevron.right") { reader.find(query) }
                .disabled(query.isEmpty)
                .help("下一个匹配")
                .accessibilityIdentifier("pdfNextMatch")
        }
        .labelStyle(.iconOnly)
        .padding([.horizontal, .bottom], 6)
    }
}

private struct PDFOutlineRows: View {
    let rows: [PDFReader.Outline.Row]
    let select: (PDFDestination) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                let page = row.destination?.page
                Button {
                    if let destination = row.destination { select(destination) }
                } label: {
                    HStack {
                        Text(verbatim: row.label ?? "无标题").lineLimit(2)
                        Spacer()
                        if let page, let document = page.document {
                            Text("\(document.index(for: page) + 1)").foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                    .padding(.leading, CGFloat(min(row.depth, 8)) * 12)
                    .contentShape(Rectangle())
                }
                .disabled(page == nil)
                .buttonStyle(.plain)
                .accessibilityIdentifier("pdfSection.\(row.label ?? "")")
            }
        }
    }
}
#endif
