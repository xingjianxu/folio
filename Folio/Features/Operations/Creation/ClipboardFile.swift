import Foundation

/// Snapshot only on explicit opt-in. Name corrections never reread the pasteboard.
struct ClipboardFile: Equatable {
    enum Format: String, CaseIterable {
        case text = "txt", markdown = "md", png

        var title: String {
            switch self {
            case .text: "纯文本（.txt）"
            case .markdown: "Markdown（.md）"
            case .png: "PNG 图片（.png）"
            }
        }
    }

    private let contents: [Format: Data]
    private(set) var format: Format
    var formats: [Format] { Format.allCases.filter { contents[$0] != nil } }
    var bytes: Data { contents[format]! }

    init(text: String?, png: Data?) throws {
        var choices: [Format: Data] = [:]
        if let text, !text.isEmpty {
            let data = Data(text.utf8)
            choices[.text] = data
            choices[.markdown] = data
        }
        if let png, !png.isEmpty { choices[.png] = png }
        guard !choices.isEmpty else { throw ActionFailure.rejected("请先复制文本或图片。") }
        let supported = choices.filter { $0.value.count <= FileActionPlan.initialContentLimit }
        guard let first = Format.allCases.first(where: { supported[$0] != nil }) else {
            throw ActionFailure.rejected("剪贴板内容超过 4 MB，请复制较小的文本或图片。")
        }
        contents = supported
        format = first
    }

    mutating func select(_ choice: Format) {
        if contents[choice] != nil { format = choice }
    }
}
