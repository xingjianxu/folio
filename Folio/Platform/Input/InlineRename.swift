import SwiftUI

extension BrowserItem {
    var renameSelection: NSRange {
        let name = fileName as NSString
        let length = kind == .directory || name.pathExtension.isEmpty
            ? name.length : (name.deletingPathExtension as NSString).length
        return NSRange(location: 0, length: length)
    }
}

extension View {
    @ViewBuilder func renamable(_ item: BrowserItem, in browser: BrowserState?) -> some View {
        if let browser, let edit = browser.nameEdit, edit.item?.id == item.id,
           edit.item?.resource?.address == item.resource?.address, !edit.usesRenameBar {
            RenameField(browser: browser, edit: edit)
                .id(edit.id)
        } else {
            self
        }
    }
}

struct RenamePresentation: ViewModifier {
    let browser: BrowserState

    func body(content: Content) -> some View {
        content.overlay(alignment: browser.presentedKind == .gallery ? .top : .bottom) {
            if let edit = browser.nameEdit, let item = edit.item {
                VStack(alignment: .leading, spacing: 4) {
                    if edit.usesRenameBar {
                        HStack {
                            Image(item: item).fileIconSize(18)
                            RenameField(browser: browser, edit: edit)
                        }
                    }
                    if browser.isArchiveListing {
                        Text("将校验并重新打包，原有注释和扩展字段可能丢失。")
                    }
                    if let message = edit.message {
                        Text(message).accessibilityIdentifier("itemNameError")
                        if edit.pendingRequest != nil { Text("按 Return 查询原请求，按 Esc 关闭。") }
                    }
                }
                .font(.callout)
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .padding(6)
                .opacity(edit.usesRenameBar || edit.message != nil || browser.isArchiveListing ? 1 : 0)
                .background(CreationEditorKeys())
                .task(id: edit.id) {
                    // Some visualizations have no visible label for the selection.
                    try? await Task.sleep(for: .milliseconds(350))
                    if !Task.isCancelled, edit.renameFieldID == nil { edit.usesRenameBar = true }
                }
                .onChange(of: browser.currentLocation) { edit.cancelRename(in: browser) }
                .onChange(of: browser.selectedIDs) { edit.cancelRename(in: browser) }
                .onDisappear { edit.cancelRename(in: browser) }
            }
        }
    }
}

private struct RenameField: NSViewRepresentable {
    let browser: BrowserState
    let edit: BrowserNameEdit

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.stringValue = edit.name
        field.source = self
        field.delegate = field
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityIdentifier("itemName")
        field.setAccessibilityLabel("新名称")
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let editable = !edit.isSubmitting && edit.pendingRequest == nil
        if let editor = field.currentEditor(), editor.isEditable != editable {
            editor.isEditable = editable
        }
    }

    static func dismantleNSView(_ field: Field, coordinator: ()) {
        if let source = field.source, source.edit.renameFieldID == field.id {
            source.edit.renameFieldID = nil
            // A native cell can be recycled without ending its editing session.
            Task { @MainActor in
                guard source.edit.renameFieldID == nil, !source.edit.usesRenameBar else { return }
                source.edit.cancelRename(in: source.browser)
            }
        }
        field.delegate = nil
        field.source = nil
    }

    final class Field: NSTextField, NSTextFieldDelegate {
        let id = UUID()
        var source: RenameField?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, let window, let source, source.browser.nameEdit === source.edit,
                      window.makeFirstResponder(self), let editor = currentEditor() else { return }
                source.edit.renameFieldID = id
                if let item = source.edit.item, source.edit.name == item.fileName {
                    editor.selectedRange = item.renameSelection
                }
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let source, !source.edit.isSubmitting, source.edit.pendingRequest == nil else { return }
            source.edit.name = stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let source else { return }
            Task { @MainActor [weak self] in
                guard let self, source.edit.renameFieldID == id, currentEditor() == nil else { return }
                source.edit.cancelRename(in: source.browser)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let source, !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)):
                if !source.edit.isSubmitting {
                    source.edit.cancelRename(in: source.browser)
                    source.browser.listFocusRequest = UUID()
                }
            case #selector(NSResponder.insertNewline(_:)):
                Task { @MainActor [weak self] in
                    guard !source.edit.isSubmitting else { return }
                    await source.edit.confirmRename(in: source.browser)
                    // A row or pane can disappear while the file operation runs.
                    guard self?.currentEditor() != nil else {
                        if source.edit.renameFieldID == nil || source.edit.renameFieldID == self?.id {
                            source.edit.cancelRename(in: source.browser)
                        }
                        return
                    }
                    if source.browser.nameEdit == nil { source.browser.listFocusRequest = UUID() }
                }
            default: return false
            }
            return true
        }
    }
}
