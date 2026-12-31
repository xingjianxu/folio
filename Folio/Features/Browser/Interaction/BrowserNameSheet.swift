import SwiftUI

struct BrowserNameSheet: View {
    let browser: BrowserState
    @Bindable var edit: BrowserNameEdit
    @FocusState private var editing: Bool

    var body: some View {
        if let report = edit.moveReport {
            GroupMoveReport(job: report) { browser.nameEdit = nil }
        } else if edit.command == .newClipboardFile && edit.draft.clipboard == nil {
            VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.large) {
                Label(edit.command.title, systemImage: edit.command.symbol).font(.headline)
                Text(edit.message ?? "请先复制文本、网页链接或图片。")
                    .accessibilityIdentifier("clipboardError")
                HStack {
                    Spacer()
                    Button("取消") { browser.nameEdit = nil }.keyboardShortcut(.cancelAction)
                    Button("重新读取") { edit.readClipboard() }.keyboardShortcut(.defaultAction)
                }
            }
            .frame(width: 360)
            .padding(20)
        } else {
            form
        }
    }

    @ViewBuilder private var form: some View {
        let recovering = edit.pendingRequest != nil
        let batch = edit.draft.isBatch
        let copying = edit.draft.template != nil
        VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.large) {
            HStack {
                Label(edit.command.title, systemImage: edit.command.symbol)
                    .font(.headline)
                Spacer()
                if edit.command != .newClipboardFile {
                    Toggle("多级 / 批量", isOn: $edit.draft.isBatch)
                        .accessibilityIdentifier("batchCreation")
                        .disabled(edit.isSubmitting || recovering || copying || edit.draft.moveSelection ||
                                  edit.draft.clipboard != nil || edit.draft.lines.count > 1)
                }
            }
            VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.medium) {
                if batch {
                    Text("每行一项，用 / 分隔层级。缺少的上级文件夹会自动创建。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $edit.draft.name)
                        .frame(height: 74)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.4)))
                        .accessibilityIdentifier("creationPaths")
                        .focused($editing)
                } else {
                    let nested = edit.command == .newFolder && !edit.draft.moveSelection && !copying
                    TextField(nested ? "名称，可用 / 分隔层级" : "名称", text: $edit.name)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("itemName")
                        .focused($editing)
                }
                if !batch, edit.draft.clipboard == nil, !edit.draft.moveSelection {
                    StaticTemplateOptions(edit: edit)
                }
                if let selection = edit.selection, !batch, !copying {
                    let problem = selection.problem(.move, destination: nil)
                    Toggle("将所选 \(selection.items.count) 项移入新文件夹", isOn: $edit.draft.moveSelection)
                        .accessibilityIdentifier("moveSelection")
                        .disabled(problem != nil)
                        .help(problem ?? selection.items.map(\.name).joined(separator: "\n"))
                }
                if (edit.command == .newFile || edit.command == .newClipboardFile) && !copying {
                    #if os(macOS)
                    if !batch {
                        ClipboardCreationOptions(draft: $edit.draft, required: edit.command == .newClipboardFile)
                    }
                    #endif
                    if edit.draft.clipboard == nil {
                        TextField("扩展名（可选，例如 txt）", text: $edit.draft.fileExtension)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("creationExtension")
                    }
                }
                if !copying && edit.draft.lines.count <= 1 {
                    Toggle(edit.command == .newFolder ? "创建后进入文件夹" : "创建后打开文件",
                           isOn: $edit.draft.openAfterCreation)
                        .accessibilityIdentifier("openAfterCreation")
                }
            }
            .disabled(edit.isSubmitting || recovering)
            if let message = edit.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("itemNameError")
                if !edit.failures.isEmpty {
                    ScrollView {
                        Text(edit.failures.joined(separator: "\n"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 58)
                    .scrollBounceBehavior(.basedOnSize)
                }
            } else {
                Text("所在文件夹：\(edit.folder)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if edit.isSubmitting { ProgressView().controlSize(.small) }
                Spacer()
                Button(recovering ? "关闭" : "取消") { browser.nameEdit = nil }
                    .keyboardShortcut(.cancelAction)
                let confirm = edit.draft.moveSelection ? "创建并移动" : "创建"
                Button(recovering ? "查询原请求" : confirm) {
                    Task {
                        await edit.submit(in: browser, opener: .shared)
                        editing = true
                    }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("confirmItemName")
                .disabled(edit.name.isEmpty || edit.draft.lines.isEmpty)
            }
            .disabled(edit.isSubmitting)
        }
        .frame(width: 360)
        .padding(20)
        #if os(macOS)
        .background(CreationEditorKeys())
        #endif
        .interactiveDismissDisabled(edit.isSubmitting)
        .onAppear { editing = true }
        .onChange(of: batch) { editing = true }
    }
}
