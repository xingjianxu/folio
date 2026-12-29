import SwiftUI

struct CommandCenter: View {
    let context: CommandContext
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var index = 0
    @State private var nextCommand: (() -> Void)?
    @FocusState private var searching: Bool

    var body: some View {
        let results = CommandResult.search(query, in: context)
        VStack(spacing: FolioVisualStyle.Spacing.medium) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($searching)
                    .accessibilityIdentifier("commandQuery")
                    .onKeyPress(.return) {
                        if results.indices.contains(index) { run(results[index]) }
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        index = max(index - 1, 0)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        index = min(index + 1, max(results.count - 1, 0))
                        return .handled
                    }
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if results.isEmpty {
                let emptyMessage: String = if context.spaces?.matches(query) != nil {
                    "没有匹配的工作空间"
                } else if context.tags?.matchesNavigation(query) != nil {
                    "没有匹配的标签"
                } else if context.collections?.matches(query) != nil {
                    "没有匹配的集合"
                } else {
                    "没有匹配的文件或命令"
                }
                Text(emptyMessage)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("noCommandResults")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: FolioVisualStyle.Spacing.small) {
                            ForEach(results) { result in
                                row(result, selected: results.indices.contains(index) && results[index].id == result.id)
                            }
                        }
                    }
                    .onChange(of: index) {
                        if results.indices.contains(index) { proxy.scrollTo(results[index].id) }
                    }
                }
            }
            Text(context.layout?.direction.sourcePath ?? "")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(FolioVisualStyle.Spacing.large)
        .frame(width: 420, height: 240)
        .onAppear { searching = true }
        .onDisappear { nextCommand?() }
        .onChange(of: query) { index = 0 }
    }

    private var prompt: String {
        var prompt = "搜索文件、> 命令"
        if context.tags != nil { prompt += "、# 标签" }
        if context.collections != nil { prompt += "、: 集合" }
        if context.spaces != nil { prompt += "、@ 空间" }
        return prompt
    }

    private func row(_ result: CommandResult, selected: Bool) -> some View {
        Button {
            run(result)
        } label: {
            HStack {
                Label { Text(result.title) } icon: {
                    if let directory = result.directory {
                        Image(localResource: directory).fileIconSize()
                    } else {
                        Image(systemName: result.symbol)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer()
                if selected {
                    Image(systemName: "return").accessibilityHidden(true)
                }
            }
            .padding(FolioVisualStyle.Spacing.medium)
            .contentShape(Rectangle())
            .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func run(_ result: CommandResult) {
        // The command sheet must close before presenting an operation sheet.
        // Neither a late directory refresh nor a new pane may retarget the action.
        if case .activateSpace = result.id {
            nextCommand = { [context] in result.id.perform(in: context) }
            dismiss()
            return
        }
        switch result.id {
        case .navigateTag, .navigateCollection:
            nextCommand = { [context] in result.id.perform(in: context) }
            dismiss()
            return
        default: break
        }
        let source = context.browser.currentLocation
        let selected = context.browser.selectedIDs
        let resultSelection = context.browser.resultSelection
        let destination = context.target?.currentLocation
        let sourceID = context.browser.directory?.resource?.id
        let destinationID = context.target?.directory?.resource?.id
        nextCommand = { [context] in
            guard context.browser.currentLocation == source, context.browser.selectedIDs == selected,
                  context.browser.resultSelection == resultSelection,
                  context.browser.directory?.resource?.id == sourceID,
                  context.target?.currentLocation == destination,
                  context.target?.directory?.resource?.id == destinationID else { return }
            result.id.perform(in: context)
        }
        dismiss()
    }
}
