#if os(macOS)
import SwiftUI

struct BinaryPreviewView: View {
    let reference: SavedResource
    let localFiles: LocalDirectorySource

    private enum Request: Equatable {
        case page(UInt64)
        case search(String, UInt64)
        case locate(BinaryPreview.Extract)
    }

    @State private var request: Request? = .page(0)
    @State private var page: BinaryPreview.Page?
    @State private var query = ""
    @State private var match: Range<UInt64>?
    @State private var nextSearch: UInt64 = 0
    @State private var missing = false
    @State private var failed = false
    @State private var showStrings = false

    var body: some View {
        let operation = request
        VStack(spacing: 0) {
            if failed {
                Text("文件已更改或无法读取，请刷新预览")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("binaryFailure")
            } else if let page {
                if page.size == 0 {
                    Text("空文件").foregroundStyle(.secondary)
                        .accessibilityIdentifier("binaryEmpty")
                } else {
                    controls
                    Divider()
                    rows(page)
                    Divider()
                    navigation(page)
                }
            } else {
                ProgressView()
            }
        }
        .controlSize(.small)
        .task(id: operation) {
            guard let operation else { return }
            do {
                let result = try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
                    try await load(operation, from: BinaryPreview(read: read))
                }
                guard operation == request, !Task.isCancelled else { return }
                if let loaded = result.page { page = loaded }
                match = result.match
                missing = result.page == nil
                switch operation {
                case .search: nextSearch = match.map { $0.lowerBound + 1 } ?? 0
                case .locate: nextSearch = 0
                case .page: break
                }
                request = nil
            } catch {
                guard operation == request, !Task.isCancelled else { return }
                failed = true
                request = nil
            }
        }
    }

    private func load(_ operation: Request, from preview: BinaryPreview) async throws
        -> (page: BinaryPreview.Page?, match: Range<UInt64>?) {
        let range: Range<UInt64>
        switch operation {
        case .page(let offset):
            let page = try await preview.page(containing: offset)
            let visible = offset..<min(page.size, offset + BinaryPreview.pageSize)
            return (page, match?.overlaps(visible) == true ? match : nil)
        case .search(let text, let start):
            guard let found = try await preview.find(text, from: start) else { return (nil, nil) }
            range = found
        case .locate(let item):
            range = try await preview.locate(item)
        }
        return (try await preview.page(containing: range.lowerBound), range)
    }

    private var controls: some View {
        HStack(spacing: 6) {
            TextField("查找 UTF-8 字符串", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("binarySearch")
                .onSubmit(search)
                .onChange(of: query) {
                    if case .search = request { request = nil }
                    nextSearch = 0
                    match = nil
                    missing = false
                }
            if case .search = request {
                Button("停止查找", systemImage: "stop.fill") { request = nil }
                    .labelStyle(.iconOnly)
            } else {
                Button("查找下一个", systemImage: "magnifyingglass", action: search)
                    .labelStyle(.iconOnly)
                    .disabled(query.isEmpty || request != nil)
                    .accessibilityIdentifier("binaryFind")
            }
            Button("提取字符串") { showStrings = true }
                .fixedSize()
                .disabled(request != nil)
                .accessibilityIdentifier("binaryStrings")
                .popover(isPresented: $showStrings) {
                    ExtractedStrings(reference: reference, localFiles: localFiles) { item in
                        showStrings = false
                        request = .locate(item)
                    }
                }
        }
        .padding(6)
    }

    private func search() {
        guard !query.isEmpty, request == nil else { return }
        request = .search(query, nextSearch)
    }

    private func rows(_ page: BinaryPreview.Page) -> some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(page.rows) { row in
                        let hit = match?.overlaps(row.id..<(row.id + UInt64(BinaryPreview.rowSize))) == true
                        Text(verbatim: row.line)
                            .textSelection(.enabled)
                            .padding(.horizontal, 4)
                            .background(hit ? Color.accentColor.opacity(0.2) : .clear)
                            .accessibilityIdentifier("binaryRow.\(row.id)")
                            .id(row.id)
                    }
                }
                .font(.callout.monospaced())
                .padding(6)
            }
            .onAppear {
                if let match, match.lowerBound >= page.offset {
                    let width = UInt64(BinaryPreview.rowSize)
                    proxy.scrollTo(match.lowerBound / width * width, anchor: .topLeading)
                }
            }
        }
        // A search for the first byte must also reset a manually scrolled page.
        .id(match)
        .id(page.offset)
    }

    private func navigation(_ page: BinaryPreview.Page) -> some View {
        HStack(spacing: 6) {
            Button("上一页", systemImage: "chevron.left") { request = .page(page.offset - BinaryPreview.pageSize) }
                .disabled(page.number == 1)
                .accessibilityIdentifier("binaryPrevious")
            Text("\(page.number) / \(page.count)").monospacedDigit()
                .accessibilityIdentifier("binaryPage")
            Button("下一页", systemImage: "chevron.right") { request = .page(page.offset + BinaryPreview.pageSize) }
                .disabled(page.number == page.count)
                .accessibilityIdentifier("binaryNext")
            if missing {
                Text("未找到更多匹配").foregroundStyle(.secondary)
                    .accessibilityIdentifier("binaryMissing")
            } else if let match {
                Text(verbatim: "0x" + BinaryPreview.address(match.lowerBound))
                    .monospaced().textSelection(.enabled)
                    .accessibilityIdentifier("binaryOffset")
            }
        }
        .labelStyle(.iconOnly)
        .font(.caption)
        .disabled(request != nil)
        .padding(.vertical, 4)
    }
}

private struct ExtractedStrings: View {
    let reference: SavedResource
    let localFiles: LocalDirectorySource
    let locate: (BinaryPreview.Extract) -> Void
    @State private var start: UInt64 = 0
    @State private var strings: BinaryPreview.Strings?
    @State private var failed = false

    var body: some View {
        let offset = start
        VStack {
            Text("连续 4 个以上可打印 ASCII 字符").font(.caption).foregroundStyle(.secondary)
            if failed {
                Text("文件已更改或无法读取")
            } else if let strings {
                if strings.items.isEmpty {
                    Text("没有更多字符串").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading) {
                            ForEach(strings.items) { item in
                                HStack {
                                    Button(BinaryPreview.address(item.id)) { locate(item) }
                                        .buttonStyle(.link)
                                        .accessibilityIdentifier("binaryLocate.\(item.id)")
                                        .help("定位到此偏移")
                                    Text(verbatim: item.text + (item.clipped ? "…" : ""))
                                        .lineLimit(1).textSelection(.enabled)
                                        .help(item.text)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        .font(.callout.monospaced())
                    }
                    .id(offset)
                }
                HStack {
                    if start != 0 { Button("回到开头") { start = 0 } }
                    if let next = strings.next { Button("下一批") { start = next } }
                }
            } else {
                ProgressView("正在提取…")
            }
        }
        .padding(12)
        .frame(width: 340, height: 240)
        .task(id: offset) {
            strings = nil
            do {
                let result = try await localFiles.context.withLocalRead(for: reference.reference.id) { read in
                    try await BinaryPreview(read: read).strings(from: offset)
                }
                if !Task.isCancelled, start == offset { strings = result }
            } catch {
                if !Task.isCancelled, start == offset { failed = true }
            }
        }
    }
}
#endif
