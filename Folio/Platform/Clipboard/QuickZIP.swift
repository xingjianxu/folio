import AppKit

/// All windows share one pasteboard. Record the user's intent at click time, before any
/// directory lookups or queue delays. Nothing about the clipboard survives a relaunch.
@MainActor
final class QuickZIP {
    static let shared = QuickZIP(downloads: FolioConfiguration.downloadsDirectory, board: .general)

    private let downloads: URL
    private let board: NSPasteboard
    private let copy: @MainActor (BrowserItem, FolioSourceKey, NSPasteboard) throws -> Void
    private var latest: UUID?

    init(downloads: URL, board: NSPasteboard,
         copy: @escaping @MainActor (BrowserItem, FolioSourceKey, NSPasteboard) throws -> Void = {
             try FileClipboard.write([$0], from: $1, to: $2)
         }) {
        self.downloads = downloads
        self.board = board
        self.copy = copy
    }

    @discardableResult
    func start(_ items: [BrowserItem], in browser: BrowserState) -> Task<Void, Never> {
        let request = UUID()
        latest = request
        browser.latestQuickZIP = request
        let change = board.changeCount
        browser.archiveNotice = nil
        let roots = FileOperationBatch.outermost(items)
        let location = browser.currentLocation
        let directoryID = browser.directory?.resource?.id
        return Task {
            do {
                guard let source = location?.fileLocation?.source else { throw DirectoryFailure(.stale) }
                let folder = try await Self.destination(downloads, source: source)
                guard browser.currentLocation == location, browser.directory?.resource?.id == directoryID,
                      browser.archive == nil else { throw DirectoryFailure(.stale) }
                let plan = try ArchivePlan(.create(roots), browser: browser, drop: folder)
                if roots.count != items.count {
                    _ = try await FileOperationBatch.resolve(items, source: source, page: plan.localFiles.page)
                }
                let base = items.count == 1 ? WindowsZIPNames.leaf(items[0].fileName) : "Archive"
                let settings = ArchiveSettings(name: WindowsZIPNames.numbered(base + ".zip", 1),
                                               level: 6, format: .zip, method: "Deflate", quickZIP: true)
                let job = try await plan.submit(settings, destination: folder)
                let result = try await plan.localFiles.actions.watch(job.summary)
                if result.summary.state == .cancelled { return }
                guard result.summary.state == .succeeded, let item = result.items.first, item.hasOutput else {
                    let reason = result.itemFailures.first?.failure ?? result.failure
                    throw ActionFailure.rejected(reason.isEmpty ? "压缩未完成，请在任务面板查看详情。" : reason)
                }
                let name = item.output.fileName
                let adjusted = item.archiveNamesAdjusted == true ? "，已调整不兼容 Windows 的名称" : ""
                let saved = "“\(name)”已存到下载文件夹\(adjusted)"
                guard browser.latestQuickZIP == request else { return }
                do {
                    let output = try await Self.verifiedFile(item.output)
                    guard browser.latestQuickZIP == request else { return }
                    guard latest == request else {
                        browser.archiveNotice = saved + "。已发起新的压缩，未自动复制。"
                        return
                    }
                    guard board.changeCount == change else {
                        browser.archiveNotice = saved + "。剪贴板已更改，未自动复制。"
                        return
                    }
                    try copy(output, source, board)
                    browser.archiveNotice = "已压缩并复制“\(name)”\(adjusted)"
                } catch {
                    browser.archiveError = saved + "，但未能复制。\(error.localizedDescription)"
                }
            } catch is CancellationError {
                return
            } catch {
                browser.archiveError = error.localizedDescription
            }
        }
    }

    @concurrent
    private static func destination(_ directory: URL, source: FolioSourceKey) async throws -> FolioResource {
        guard let folder = try? LocalFiles.resource(at: directory, source: source),
              folder.address.local.kind == .directory, folder.capabilities.list, folder.capabilities.write else {
            throw ActionFailure.rejected("下载文件夹不可用，请检查目录和读写权限。")
        }
        return folder
    }

    @concurrent
    private static func verifiedFile(_ output: FolioResource) async throws -> BrowserItem {
        guard output.address.local.kind == .file else { throw ActionFailure.invalidResponse }
        _ = try LocalFiles.resolve(output.archiveSource)
        return LocalDirectorySource.item(.with { $0.resource = output })
    }
}
