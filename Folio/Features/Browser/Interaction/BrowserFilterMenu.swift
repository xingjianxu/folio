import SwiftUI

struct BrowserFilterMenu: View {
    @Bindable var browser: BrowserState

    private var title: String {
        switch browser.filterOptions.syntax {
        case .wildcard: "通配符"
        case .regex: "正则"
        default: "模糊"
        }
    }

    private var summary: String {
        let options = browser.filterOptions
        var labels = [title]
        if options.caseSensitive { labels.append("区分大小写") }
        if options.multipleTerms { labels.append("多关键词") }
        if !options.filterFolders { labels.append("保留文件夹") }
        return labels.joined(separator: "，")
    }

    var body: some View {
        Menu {
            Picker("匹配方式", selection: $browser.filterOptions.syntax) {
                Text("模糊匹配").tag(FolioNameQuery.Syntax.fuzzy)
                Text("通配符（* 和 ?）").tag(FolioNameQuery.Syntax.wildcard)
                Text("正则表达式").tag(FolioNameQuery.Syntax.regex)
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("区分大小写", isOn: $browser.filterOptions.caseSensitive)
            Toggle("多关键词（空格分隔，全部匹配）", isOn: $browser.filterOptions.multipleTerms)
            Toggle("过滤文件夹", isOn: $browser.filterOptions.filterFolders)
            Divider()
            Button("恢复默认条件") { browser.filterOptions = BrowserFilterOptions() }
                .disabled(browser.filterOptions == BrowserFilterOptions())
        } label: {
            Text(title)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("过滤条件（\(summary)）")
        .accessibilityLabel("过滤条件")
        .accessibilityValue(summary)
        .accessibilityIdentifier("filterOptions")
    }
}
