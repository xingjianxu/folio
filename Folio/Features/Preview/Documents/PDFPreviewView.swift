#if os(macOS)
import PDFKit
import SwiftUI

struct PDFPreviewView: View {
    let reader: PDFReader
    @State private var page = 1
    @State private var thumbnails = false
    @State private var outline = false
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
        .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: reader.view)
            .receive(on: DispatchQueue.main)) { _ in
            page = reader.pageNumber
        }
        .onDisappear { reader.resetSearch() }
    }

    private var navigation: some View {
        HStack(spacing: 6) {
            Button("页缩略图", systemImage: "sidebar.left") { thumbnails.toggle() }
                .help("页缩略图")
                .accessibilityIdentifier("pdfThumbnails")
            Button("大纲", systemImage: "list.bullet.indent") { outline.toggle() }
                .help("大纲")
                .accessibilityIdentifier("pdfOutline")
                .popover(isPresented: $outline) {
                    if let root = reader.document.outlineRoot, root.numberOfChildren > 0 {
                        ScrollView {
                            PDFOutlineRows(node: root) { destination in
                                outline = false
                                reader.view.go(to: destination)
                            }
                        }
                        .frame(width: 280, height: 220)
                    } else {
                        Text("此 PDF 没有大纲").foregroundStyle(.secondary)
                            .padding().accessibilityIdentifier("pdfNoOutline")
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
    let node: PDFOutline
    var depth = 0
    let select: (PDFDestination) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(0..<node.numberOfChildren, id: \.self) { index in
                if let child = node.child(at: index) {
                    let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                    let page = destination?.page
                    Button {
                        if let destination { select(destination) }
                    } label: {
                        HStack {
                            Text(verbatim: child.label ?? "无标题").lineLimit(2)
                            Spacer()
                            if let page, let document = page.document {
                                Text("\(document.index(for: page) + 1)").foregroundStyle(.secondary)
                            }
                        }
                        .padding(6)
                        .padding(.leading, CGFloat(min(depth, 8)) * 12)
                        .contentShape(Rectangle())
                    }
                    .disabled(page == nil)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("pdfSection.\(child.label ?? "")")
                    if child.numberOfChildren > 0, depth < 64 {
                        PDFOutlineRows(node: child, depth: depth + 1, select: select)
                    }
                }
            }
        }
    }
}
#endif
