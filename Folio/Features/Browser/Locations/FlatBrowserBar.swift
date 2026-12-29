import SwiftUI

struct FlatBrowserBar: View {
    let browser: BrowserState
    let options: FlatOptions
    @State private var editing = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls
            controls.labelStyle(.iconOnly)
        }
        .lineLimit(1)
        .buttonStyle(.borderless)
        .padding(.horizontal, FolioVisualStyle.Spacing.medium)
        .padding(.vertical, FolioVisualStyle.Spacing.small)
        .background(.bar)
        .sheet(isPresented: $editing) {
            FlatOptionsSheet(browser: browser, options: options)
        }
    }

    private var controls: some View {
        HStack(spacing: FolioVisualStyle.Spacing.medium) {
            Menu {
                ForEach(FlatOptions.Mode.allCases, id: \.self) { mode in
                    Button(mode.rawValue) {
                        var next = options
                        next.mode = mode
                        browser.showFlat(next)
                    }
                }
            } label: {
                Label(options.mode.rawValue, systemImage: "square.stack.3d.down.right")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("flatMode")
            Button("平铺条件", systemImage: "slider.horizontal.3") { editing = true }
                .help("设置递归深度、排除目录、隐藏项目和文件类型")
                .accessibilityIdentifier("flatOptions")
            Spacer(minLength: 0)
            Button("前往原位置", systemImage: "arrow.up.forward.app", action: browser.showFlatOrigin)
                .disabled(browser.requestID != nil || browser.focusedItem?.flatOrigin == nil)
                .help(browser.focusedItem?.flatOrigin?.label ?? "选择一项后前往原位置")
                .accessibilityIdentifier("flatOrigin")
            if browser.requestID != nil {
                ProgressView().controlSize(.small).accessibilityLabel("正在扫描")
            } else {
                Button("重新扫描", systemImage: "arrow.clockwise") { browser.showFlat(options) }
                    .help("重新扫描当前目录")
                    .accessibilityIdentifier("refreshFlat")
            }
            Button("关闭平铺", systemImage: "xmark.circle.fill", action: browser.closeFlat)
                .help("关闭平铺，返回原目录")
                .accessibilityIdentifier("closeFlat")
        }
    }
}

private struct FlatOptionsSheet: View {
    let browser: BrowserState
    @State var options: FlatOptions
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("平铺条件", systemImage: "slider.horizontal.3").font(.headline)
            Form {
                TextField("递归深度", text: $options.depth, prompt: Text("不限，直接子项为第 1 层"))
                    .accessibilityIdentifier("flatDepth")
                TextField("排除目录", text: $options.excluded, prompt: Text("如 build, docs/cache"))
                    .accessibilityIdentifier("flatExcluded")
                TextField("文件类型", text: $options.extensions, prompt: Text("如 jpg, png"))
                    .disabled(options.mode == .empty)
                    .accessibilityIdentifier("flatExtensions")
                Toggle("忽略隐藏的文件和目录", isOn: $options.excludeHidden)
                Text("多个条件用逗号分隔。目录名适用于每一层，路径从当前目录算起。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .textFieldStyle(.roundedBorder)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
            }
            HStack {
                Button("重置") {
                    options = FlatOptions(mode: options.mode)
                    error = nil
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    guard let location = browser.currentLocation?.fileLocation else { return }
                    do {
                        _ = try options.request(at: location)
                        browser.showFlat(options)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("applyFlat")
            }
        }
        .frame(width: 360)
        .padding(20)
    }
}
