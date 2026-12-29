import SwiftUI
import UniformTypeIdentifiers

struct InspectorRelationChoice: Identifiable {
    let id: String
    let title: String
}

@MainActor
struct InspectorRelationEnvironment {
    let client: InspectorRelationClient
    let files: [FolioResource]
    let collections: [InspectorRelationChoice]
    let open: (FolioInspectorRelationTarget, InspectorRelationTargetKey) -> Bool

    func navigate(to key: InspectorRelationTargetKey) async throws {
        let target = try await client.resolve(key)
        try Task.checkCancellation()
        guard !target.name.isEmpty, open(target, key) else { throw InspectorRelationError.unavailable }
    }
}

@MainActor
struct InspectorRelationContext {
    let environment: InspectorRelationEnvironment
    let define: (AttributeScope, String) async throws -> Void
}

private enum InspectorRelationError: LocalizedError {
    case unavailable
    var errorDescription: String? { "关联目标不可用" }
}

private func relationErrorText(_ error: any Error) -> String {
    error.localizedDescription
}

struct InspectorRelationDefinitionButton: View {
    let scope: AttributeScope
    let create: (AttributeScope, String) async throws -> Void
    @State private var showing = false
    @State private var title = ""
    @State private var error: String?
    @State private var saving = false
    @State private var presentation = 0

    var body: some View {
        Button("添加关联字段", systemImage: "link.badge.plus") {
            presentation += 1
            title = ""
            error = nil
            showing = true
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .accessibilityIdentifier(scope == .global ? "inspectorRelationAddField" : "inspectorProjectRelationAddField")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("关联字段名称", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("inspectorRelationFieldName")
                    .onSubmit(save)
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Button("取消") { showing = false }
                    Spacer()
                    Button("添加", action: save)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("inspectorRelationSaveField")
                        .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding()
            .frame(width: 240)
        }
    }

    private func save() {
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saving, !label.isEmpty else { return }
        saving = true
        error = nil
        Task { [opening = presentation, draft = title] in
            defer { saving = false }
            do {
                try await create(scope, label)
                guard opening == presentation, draft == title else { return }
                showing = false
            } catch {
                guard opening == presentation, draft == title else { return }
                self.error = relationErrorText(error)
            }
        }
    }
}

struct InspectorRelationField: View {
    private enum PickedFile: Hashable {
        case browser(FolioResource)
        case panel(URL)
    }

    private struct Refresh: Hashable {
        let key: InspectorRelationTargetKey?
        let revision: Int
    }

    let value: AttributeSelectionValue
    let context: InspectorRelationEnvironment
    let fieldKey: String
    let readOnly: Bool
    let revision: Int
    let apply: (InspectorRelationTargetKey?) -> Void

    @State private var resolved: FolioInspectorRelationTarget?
    @State private var error: String?
    @State private var showingPanel = false
    @State private var pickedFile: PickedFile?
    @State private var navigating = false

    private var key: InspectorRelationTargetKey? {
        if case let .single(.relation(key)) = value { return key }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let key {
                if let resolved, resolved.key == key.identifier {
                    if resolved.name.isEmpty {
                        Label("关联目标不可用", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("inspectorRelationUnavailable.\(fieldKey)")
                        if key.kind == .file {
                            InspectorRelinkButton(
                                folioID: key.id, client: context.client.relinks,
                                visibleResources: context.files,
                                onConfirmed: { self.resolved = $0 },
                                open: { context.open($0, key) }
                            )
                        }
                    } else {
                        Button(resolved.name, systemImage: key.kind == .file ? "doc" : "folder") {
                            jump(to: key)
                        }
                        .buttonStyle(.link)
                        .disabled(navigating)
                        .accessibilityIdentifier("inspectorRelationOpen.\(fieldKey)")
                    }
                } else if error == nil {
                    ProgressView().controlSize(.mini)
                } else {
                    Button("重试读取目标") { jump(to: key, navigate: false) }
                        .buttonStyle(.borderless)
                }
            }
            if !readOnly {
                HStack {
                    Menu(key == nil ? "选择关联目标" : "更改目标") {
                        Button("选取其他文件…") { showingPanel = true }
                        if !context.files.isEmpty {
                            Section("当前列表中的文件") {
                                ForEach(Array(context.files.prefix(100)), id: \.id) { resource in
                                    Button(resource.displayName) { pickedFile = .browser(resource) }
                                }
                            }
                        }
                        if !context.collections.isEmpty {
                            Section("集合") {
                                ForEach(context.collections) { collection in
                                    Button(collection.title) {
                                        apply(.init(kind: .collection, id: collection.id))
                                    }
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("inspectorRelationChoose.\(fieldKey)")
                    .controlSize(.small)
                    .disabled(pickedFile != nil)
                    if value != .empty {
                        Button("清除") { apply(nil) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("inspectorRelationClear.\(fieldKey)")
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .font(.caption)
        .fileImporter(isPresented: $showingPanel, allowedContentTypes: [.item]) { result in
            switch result {
            case let .success(url):
                pickedFile = .panel(url)
            case let .failure(error):
                self.error = relationErrorText(error)
            }
        }
        .task(id: Refresh(key: key, revision: revision)) {
            resolved = nil
            error = nil
            if let key { await load(key, navigate: false) }
        }
        .task(id: pickedFile) {
            if let pickedFile { await register(pickedFile) }
        }
    }

    private func register(_ file: PickedFile) async {
        defer { if pickedFile == file { pickedFile = nil } }
        error = nil
        do {
            let key: InspectorRelationTargetKey
            switch file {
            case let .browser(resource): key = try await context.client.register(resource)
            case let .panel(url): key = try await context.client.register(url)
            }
            try Task.checkCancellation()
            apply(key)
        } catch {
            if !Task.isCancelled { self.error = relationErrorText(error) }
        }
    }

    private func jump(to key: InspectorRelationTargetKey, navigate: Bool = true) {
        navigating = true
        Task {
            defer { navigating = false }
            await load(key, navigate: navigate)
        }
    }

    private func load(_ key: InspectorRelationTargetKey, navigate: Bool) async {
        error = nil
        do {
            let target = try await context.client.resolve(key)
            try Task.checkCancellation()
            guard self.key == key else { return }
            resolved = target
            if navigate && !target.name.isEmpty && !context.open(target, key) {
                error = InspectorRelationError.unavailable.errorDescription
            }
        } catch {
            if !Task.isCancelled, self.key == key { self.error = relationErrorText(error) }
        }
    }
}

struct InspectorRelationBacklinks: View {
    private struct Refresh: Hashable {
        let target: InspectorRelationTargetKey
        let revision: Int
        let retry: Int
    }

    let target: InspectorRelationTargetKey
    let environment: InspectorRelationEnvironment
    let revision: Int
    @State private var snapshot: FolioInspectorRelationSnapshot?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("反向引用")
                    .font(FolioVisualStyle.TextRole.detail.font)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("inspectorRelationBacklinks")
                Spacer()
                Button("刷新反向引用", systemImage: "arrow.clockwise") { retry += 1 }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            if let snapshot {
                if snapshot.backlinks.isEmpty { Text("暂无反向引用").foregroundStyle(.secondary) }
                ForEach(Array(snapshot.backlinks.enumerated()), id: \.offset) { _, backlink in
                    if let source = InspectorRelationTargetKey(identifier: backlink.source.key),
                       !backlink.source.name.isEmpty {
                        Button("\(backlink.source.name) · \(backlink.fieldLabel)") {
                            Task {
                                do {
                                    try await environment.navigate(to: source)
                                } catch {
                                    self.error = relationErrorText(error)
                                }
                            }
                        }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("inspectorRelationBacklink")
                    } else {
                        Text("引用文件不可用 · \(backlink.fieldLabel)").foregroundStyle(.secondary)
                    }
                }
                if snapshot.hasMoreBacklinks {
                    Text("显示前 \(snapshot.backlinks.count) 条引用").foregroundStyle(.secondary)
                }
            } else if error == nil {
                ProgressView().controlSize(.mini)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .font(.caption)
        .task(id: Refresh(target: target, revision: revision, retry: retry)) {
            error = nil
            do {
                let snapshot = try await environment.client.backlinks(target)
                try Task.checkCancellation()
                self.snapshot = snapshot
            } catch {
                if !Task.isCancelled { self.error = relationErrorText(error) }
            }
        }
    }
}
