import SwiftUI

/// Navigate with local locations, including names that don't round
/// trip through a String. An invalid or pending request has no destination.
struct TransferFolderPicker: View {
    let localFiles: LocalDirectorySource
    let origin: FolioResource
    @Binding var destination: FolioResource?
    var allowOrigin = false

    private struct Request: Equatable {
        let id = UUID()
        let location: BrowserLocation
        var expectedID: FolioResourceID?
        var offsets: [Int64] = []
        var version: UInt64?
    }

    @State private var request: Request?
    @State private var page: FolioDirectoryPage?
    @State private var error: String?

    var body: some View {
        let location = request?.location ?? origin.transferLocation
        let path = BreadcrumbPath(location: location)
        let parent = path.components.last?.parent
        VStack(spacing: 6) {
            HStack {
                Button("上一级", systemImage: "arrow.up") {
                    if let parent { open(Request(location: parent)) }
                }
                .disabled(parent == nil)
                .accessibilityIdentifier("transferParent")
                Text(path.components.last?.displayName ?? path.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(path.text)
                if let page, let request, page.total > page.entries.count {
                    let next = page.offset + Int64(page.entries.count)
                    Button("上一页", systemImage: "chevron.left") {
                        open(Request(location: location, expectedID: page.directory.id,
                                     offsets: Array(request.offsets.dropLast()),
                                     version: request.version))
                    }
                    .disabled(request.offsets.isEmpty)
                    Button("下一页", systemImage: "chevron.right") {
                        open(Request(location: location, expectedID: page.directory.id,
                                     offsets: request.offsets + [next],
                                     version: page.hasVersion ? page.version : nil))
                    }
                    .disabled(next >= page.total || page.entries.isEmpty)
                }
            }
            .labelStyle(.iconOnly)

            Group {
                if let error {
                    VStack {
                        Label(error, systemImage: "exclamationmark.triangle")
                        Button("重新加载") { open(Request(location: location)) }
                    }
                } else if let page {
                    let folders = page.entries.filter { $0.resource.browserKind == .directory }
                    if folders.isEmpty {
                        Text(page.total > page.entries.count ? "本页没有文件夹" : "没有子文件夹")
                            .foregroundStyle(.secondary)
                    } else {
                        List(folders, id: \.resource.id) { entry in
                            Button {
                                open(Request(location: entry.resource.transferLocation, expectedID: entry.resource.id))
                            } label: {
                                HStack {
                                    Image(localResource: entry.resource).fileIconSize()
                                    Text(entry.resource.displayName).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(entry.resource.displayName)
                        }
                        .listStyle(.plain)
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 140)
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            if let page, !page.failures.isEmpty {
                Text("\(page.failures.count) 项读取失败。").foregroundStyle(.secondary)
            }
        }
        .onAppear { if request == nil { open(Request(location: location)) } }
        .task(id: request) {
            guard let request, let folder = request.location.fileLocation else { return }
            let query = DirectoryQuery(location: request.location, ascending: true, text: "", locate: false)
            var list = query.request(at: folder, offset: request.offsets.last ?? 0, limit: 256)
            if let version = request.version { list.window.expectedVersion = version }
            do {
                let page = try await localFiles.page(for: list)
                guard !Task.isCancelled, self.request == request else { return }
                guard page.directory.transferLocation == request.location,
                      request.expectedID == nil || request.expectedID == page.directory.id else {
                    throw DirectoryFailure(.stale)
                }
                self.page = page
                if allowOrigin || page.directory.id != origin.id { destination = page.directory }
            } catch {
                guard !Task.isCancelled, self.request == request else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func open(_ next: Request) {
        destination = nil
        page = nil
        error = nil
        request = next
    }
}
