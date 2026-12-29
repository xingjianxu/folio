import SwiftUI

/// The field lives in the title bar, but suggestions belong over the detail view.
/// Keep both bound to the browser that began the edit, never the next active tab.
@MainActor @Observable
final class PathEdit {
    let browser: BrowserState
    let current: BrowserLocation
    let spaces: SpaceSwitcher?
    let tags: TagSession?
    var draft: String
    var completed: BrowserLocation?
    var response: (request: PathCompletion, places: [BreadcrumbPath.Place], error: String?)?

    init(browser: BrowserState, current: BrowserLocation, spaces: SpaceSwitcher?, tags: TagSession?) {
        self.browser = browser
        self.current = current
        self.spaces = spaces
        self.tags = browser.isLive ? nil : tags
        draft = BreadcrumbPath(location: current).text
    }

    var spaceMatches: [SpaceConfiguration]? { spaces?.matches(draft) }
    var placeholder: String { tags == nil ? "路径、@ 空间" : "路径、# 标签、@ 空间" }
    var tagMatches: [TagNavigationMatch]? { spaceMatches == nil ? tags?.matchesNavigation(draft) : nil }
    var destination: BrowserLocation? {
        guard spaceMatches == nil, tagMatches == nil else { return nil }
        return BreadcrumbPath.resolve(draft, from: current, environment: browser.localFiles?.context.pathEnvironment,
                                      completed: completed)
    }
    var request: PathCompletion? {
        let target = destination
        guard target != nil, target != current else { return nil }
        return PathCompletion(draft: draft, destination: target, current: current)
    }
    var places: [BreadcrumbPath.Place] {
        response?.request == request ? response?.places ?? [] : []
    }

    func complete(_ place: BreadcrumbPath.Place) {
        completed = place.location
        draft = BreadcrumbPath(location: place.location).text + "/"
    }
}

struct PathEditor: View {
    @Bindable var edit: PathEdit
    let dismiss: () -> Void
    @FocusState private var editing: Bool

    var body: some View {
        let request = edit.request
        let error = request == edit.response?.request ? edit.response?.error : nil
        let valid = edit.destination != nil || edit.spaceMatches?.first != nil || edit.tagMatches?.first != nil
        HStack(spacing: 6) {
            #if os(macOS)
            AddressTextField(edit: edit, submit: submit, cancel: cancel, dismiss: dismiss, complete: complete)
                .frame(maxWidth: .infinity)
            #else
            TextField(edit.placeholder, text: $edit.draft)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("pathEditor")
                .focused($editing)
                .focusedValue(\.browserCommandFocus, .text)
                .task { editing = true }
                .onSubmit { submit() }
                .onKeyPress(.escape) {
                    cancel()
                    return .handled
                }
                .onKeyPress(.tab) { complete() ? .handled : .ignored }
            #endif
            if !valid || error != nil {
                let message = error ?? validationMessage
                Image(systemName: "exclamationmark.triangle")
                    .help(message)
                    .accessibilityLabel(message)
            }
            Button("取消编辑", systemImage: "xmark.circle", action: cancel)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("cancelPath")
            Button("前往", systemImage: "arrow.right.circle", action: submit)
                .foregroundStyle(valid ? Color.accentColor : .secondary)
                .disabled(!valid)
                .accessibilityIdentifier("submitPath")
        }
        .padding(.horizontal, 10)
        .task(id: request) {
            edit.response = nil
            guard let request else { return }
            do {
                try await Task.sleep(for: .milliseconds(160))
                let places = try await request.matches(using: edit.browser.localFiles)
                try Task.checkCancellation()
                edit.response = (request, places, nil)
            } catch {
                if !Task.isCancelled { edit.response = (request, [], error.localizedDescription) }
            }
        }
    }

    private var validationMessage: String {
        if edit.spaceMatches != nil { return "没有匹配的空间" }
        if edit.tagMatches != nil { return "没有匹配的标签" }
        return edit.browser.isLive ? "请输入绝对路径、~、$HOME 或 $PWD" : "找不到示例路径"
    }

    private func complete() -> Bool {
        if let space = edit.spaceMatches?.first {
            edit.draft = "@" + space.name
        } else if let tag = edit.tagMatches?.first {
            edit.draft = "#" + tag.tag.name
        } else if let first = edit.places.first {
            edit.complete(first)
        } else {
            return false
        }
        return true
    }

    private func cancel() {
        dismiss()
        edit.browser.listFocusRequest = UUID()
    }

    private func submit() {
        if let space = edit.spaceMatches?.first {
            cancel()
            edit.spaces?.activate(space.id)
        } else if let tag = edit.tagMatches?.first {
            cancel()
            edit.tags?.navigate(to: tag.tag.id, includeDescendants: true)
        } else if let destination = edit.destination {
            cancel()
            edit.browser.navigate(to: destination)
        }
    }
}

struct PathSuggestions: View {
    let edit: PathEdit
    let dismiss: () -> Void

    var body: some View {
        let spaces = edit.spaceMatches ?? []
        let tags = edit.tagMatches ?? []
        let places = edit.places
        if !spaces.isEmpty || !tags.isEmpty || !places.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(spaces) { space in
                        Button(space.name, systemImage: space.icon) {
                            dismiss()
                            edit.spaces?.activate(space.id)
                        }
                    }
                    ForEach(tags) { match in
                        Button {
                            dismiss()
                            edit.tags?.navigate(to: match.tag.id, includeDescendants: true)
                        } label: {
                            Label("#\(match.tag.name)", systemImage: match.tag.symbolName)
                        }
                        .help("筛选标签 \(match.path)（Tab 补全）")
                        .accessibilityIdentifier("completeTag.\(match.tag.id)")
                    }
                    ForEach(places) { place in
                        Button { edit.complete(place) } label: {
                            Label { Text(place.name) } icon: {
                                Image(directoryAt: place.location).fileIconSize()
                            }
                        }
                        .help("补全路径（Tab 选取第一项）")
                        .accessibilityIdentifier("completePath.\(place.name)")
                    }
                }
                .buttonStyle(.borderless)
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: 560, minHeight: 32, maxHeight: 32)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
            .padding(.horizontal, 8)
            .id(edit.draft)
        }
    }
}
