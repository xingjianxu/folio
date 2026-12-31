import Foundation

/// Keep each original line for correction. The scheduler validates raw relative
/// paths, including repeated separators, before it creates any parent.
struct CreationDraft: Equatable {
    var name = ""
    var isBatch = false
    var fileExtension = ""
    var openAfterCreation = false
    var moveSelection = false
    var clipboard: ClipboardFile?
    var template: StaticTemplate?

    mutating func useClipboard(_ file: ClipboardFile?) {
        if name.isEmpty || name == clipboard?.suggestedName {
            name = file?.suggestedName ?? ""
        }
        clipboard = file
    }

    var lines: [String] {
        isBatch ? name.split(whereSeparator: \.isNewline).map(String.init) : [name]
    }

    func paths() throws -> [String] {
        let fileExtension = clipboard?.format.rawValue ?? self.fileExtension
        guard !fileExtension.isEmpty else { return lines }
        let suffix = fileExtension.hasPrefix(".") ? String(fileExtension.dropFirst()) : fileExtension
        guard !suffix.isEmpty, !suffix.contains("/"), !suffix.utf8.contains(0),
              !suffix.split(separator: ".", omittingEmptySubsequences: false).contains(""),
              !suffix.contains(where: \.isNewline) else {
            throw ActionFailure.rejected("请输入有效扩展名，例如 txt 或 tar.gz。")
        }
        return lines.map { line in
            let leaf = line.split(separator: "/", omittingEmptySubsequences: false).last
            guard let leaf, !leaf.isEmpty, leaf != ".", leaf != "..",
                  !leaf.hasSuffix("." + suffix) else { return line }
            return line + "." + suffix
        }
    }

    func action(for command: BrowserNameCommand, in location: BrowserLocation) throws -> FileAction {
        if let template {
            guard !isBatch, !moveSelection, clipboard == nil, template.supports(command, in: location) else {
                throw ActionFailure.rejected("请选择当前数据目录中的同类模板。")
            }
            return .copyTemplate(template.source, name: name, in: location)
        }
        let paths = try paths()
        guard let first = paths.first else { throw ActionFailure.rejected("请输入名称。") }
        if let clipboard {
            guard command == .newFile || command == .newClipboardFile, !isBatch, !moveSelection else {
                throw ActionFailure.rejected("剪贴板内容只能用于新建单个文件。")
            }
            return .createFile(name: first, in: location, content: clipboard.bytes)
        }
        switch command {
        case .newFolder:
            return isBatch || first.contains("/")
                ? .createDirectories(relativePaths: paths, in: location)
                : .createDirectory(name: first, in: location)
        case .newFile:
            return isBatch ? .createFiles(relativePaths: paths, in: location) : .createFile(name: first, in: location)
        case .newClipboardFile:
            throw ActionFailure.rejected("请先复制文本、网页链接或图片。")
        case .rename:
            throw ActionFailure.rejected("请使用单项重命名。")
        }
    }

    /// A terminal batch can contain both successes and errors. Never resubmit
    /// the successful lines, even when two identical lines had different results.
    mutating func retainFailures(_ items: [FolioJobItemResult]) throws -> [String] {
        let input = lines
        let targets = try paths()
        guard items.count == input.count else { throw ActionFailure.invalidResponse }
        var failed: [String] = []
        var messages: [String] = []
        for (index, item) in items.enumerated() {
            guard item.index == index else { throw ActionFailure.invalidResponse }
            if item.state == .completed && item.hasOutput { continue }
            let reason = item.hasFailure ? item.failure : "未能完成创建。"
            failed.append(input[index])
            messages.append("\(targets[index]) · \(reason)")
        }
        if !failed.isEmpty { name = failed.joined(separator: "\n") }
        return messages
    }
}
