import SwiftUI

struct TagRuleButton: View {
    let browser: BrowserState
    @State private var showingRules = false

    var body: some View {
        if let localFiles = browser.localFiles {
            Button("规则打标", systemImage: "tag") {
                showingRules = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .frame(width: 26)
            .help("规则打标")
            .disabled(!browser.selectionIsCurrent || browser.archive != nil)
            .accessibilityIdentifier("statusTagRules")
            .sheet(isPresented: $showingRules) {
                TagRulePanel(
                    service: LocalTagRules(context: localFiles.context, instanceID: localFiles.context.instanceID),
                    selection: LocalTagRules.sources(in: browser.selectedItems),
                    loadedFiles: LocalTagRules.sources(in: browser.visibleItems)
                )
            }
        }
    }
}

private struct TagRulePanel: View {
    private enum Scope: Hashable {
        case selection, loadedFiles
    }

    private struct ReviewedRule {
        let rule: FolioTagRuleRequest
        let preview: FolioTagRulePreview
    }

    let service: LocalTagRules
    let selection: [FolioActionSource]
    let loadedFiles: [FolioActionSource]

    @Environment(\.dismiss) private var dismiss
    @State private var scope: Scope
    @State private var targets: [FolioTagRuleTarget] = []
    @State private var tagID = ""
    @State private var newTagName = ""
    @State private var matchKind: FolioTagRuleRequest.MatchKind = .nameContains
    @State private var matchText = ""
    @State private var enabled = true
    @State private var review: ReviewedRule?
    @State private var result: TagRuleResult?
    @State private var failure: String?
    @State private var busy = false

    init(service: LocalTagRules, selection: [FolioActionSource], loadedFiles: [FolioActionSource]) {
        self.service = service
        self.selection = selection
        self.loadedFiles = loadedFiles
        _scope = State(initialValue: selection.isEmpty ? .loadedFiles : .selection)
    }

    private var files: [FolioActionSource] {
        scope == .selection ? selection : loadedFiles
    }

    private var rule: FolioTagRuleRequest? {
        guard enabled, !tagID.isEmpty,
              !matchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !files.isEmpty, files.count <= LocalTagRules.maximumFiles else { return nil }
        var request = FolioTagRuleRequest()
        request.instanceID = service.instanceID
        request.enabled = enabled
        request.tagID = tagID
        request.matchKind = matchKind
        request.matchText = matchText
        request.files = files
        return request
    }

    private var currentReview: ReviewedRule? {
        guard let review, review.rule == rule else { return nil }
        return review
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("规则打标")
                .font(.headline)
            Form {
                Picker("资料库标签", selection: $tagID) {
                    Text("选择标签").tag("")
                    ForEach(targets, id: \.tagID) { target in
                        Text("\(target.path)（\(target.usageCount)）").tag(target.tagID)
                    }
                }
                .accessibilityIdentifier("tag-rule-target")

                HStack {
                    TextField("新资料库标签", text: $newTagName)
                        .accessibilityIdentifier("tag-rule-target-name")
                    Button("新建") { Task { await createTarget() } }
                        .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("tag-rule-create-target")
                }
                Picker("应用范围", selection: $scope) {
                    Text("已选文件（\(selection.count)）").tag(Scope.selection)
                    Text("当前列表已加载的文件（\(loadedFiles.count)）").tag(Scope.loadedFiles)
                }
                .accessibilityIdentifier("tag-rule-scope")

                Picker("匹配条件", selection: $matchKind) {
                    Text("名称包含").tag(FolioTagRuleRequest.MatchKind.nameContains)
                    Text("扩展名等于").tag(FolioTagRuleRequest.MatchKind.extensionEquals)
                }
                .accessibilityIdentifier("tag-rule-condition")
                TextField("匹配文字", text: $matchText)
                    .accessibilityIdentifier("tag-rule-match-text")
                Toggle("启用此规则", isOn: $enabled)
                    .accessibilityIdentifier("tag-rule-enabled")
            }
            .disabled(busy)
            .onChange(of: rule) { _, _ in
                review = nil
                result = nil
                failure = nil
            }

            if files.count > LocalTagRules.maximumFiles {
                Text("每次最多预览 \(LocalTagRules.maximumFiles) 个文件。请缩小选择范围。")
                    .foregroundStyle(.secondary)
            } else if files.isEmpty {
                Text("此范围内没有可打标的本机普通文件。")
                    .foregroundStyle(.secondary)
            }

            if let currentReview {
                preview(currentReview.preview)
            }
            if let result {
                Text("已添加 \(result.changedAssignments) 项，已有 \(result.unchangedAssignments) 项带此标签")
                    .accessibilityIdentifier("tag-rule-result")
            }
            if let failure {
                Text(failure)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("tag-rule-error")
            }

            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                Button("预览") { Task { await prepare() } }
                    .disabled(busy || rule == nil)
                    .accessibilityIdentifier("tag-rule-preview")
                Button("应用标签") { Task { await apply() } }
                    .disabled(busy || currentReview?.preview.matches.isEmpty != false)
                    .accessibilityIdentifier("tag-rule-apply")
            }
        }
        .interactiveDismissDisabled(busy)
        .padding(20)
        .frame(minWidth: 480, idealWidth: 520)
        .task { await reload() }
    }

    private func preview(_ preview: FolioTagRulePreview) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("匹配 \(preview.matches.count) 项")
                .fontWeight(.medium)
                .accessibilityIdentifier("tag-rule-preview-count")
            if !preview.matches.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(preview.matches, id: \.id) { file in
                            HStack {
                                Text(file.displayName).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(file.alreadyTagged ? "已带此标签" : "将添加标签")
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier(file.alreadyTagged ? "tag-rule-assigned" : "tag-rule-pending")
                            }
                        }
                    }
                }
                .frame(height: min(130, CGFloat(preview.matches.count) * 24))
            }
        }
    }

    private func reload() async {
        await perform {
            targets = try await service.targets()
        }
    }

    private func createTarget() async {
        let name = newTagName
        await perform {
            let target = try await service.createTarget(name)
            newTagName = ""
            targets.append(target)
            targets.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            tagID = target.tagID
        }
    }

    private func prepare() async {
        guard let rule else { return }
        review = nil
        result = nil
        await perform {
            review = ReviewedRule(rule: rule, preview: try await service.preview(rule))
        }
    }

    private func apply() async {
        guard let currentReview else { return }
        review = nil
        result = nil
        await perform {
            result = try await service.apply(currentReview.rule, reviewed: currentReview.preview)
            review = ReviewedRule(rule: currentReview.rule, preview: try await service.preview(currentReview.rule))
            targets = try await service.targets()
        }
    }

    private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            try await work()
        } catch InformationError.stale {
            failure = "文件范围已变化。请重新打开规则打标并预览。"
        } catch {
            failure = error.localizedDescription
        }
    }
}
