import Foundation
import Observation

/// Each display follows one browser tab. Track its last consumed location
/// independently of the shell's physical path (which may resolve aliases).
@MainActor @Observable
final class TerminalNavigation {
    enum Target: Equatable {
        case independent, waiting, unsupported
        case linked(pane: UUID, tab: UUID, location: BrowserLocation)
    }

    struct Update: Equatable {
        let session: UUID
        let target: Target
        let prompt: ShellPrompt?
    }

    private(set) var failure: String?
    @ObservationIgnored private var last: Target?
    @ObservationIgnored private var shellPath: Data?
    @ObservationIgnored private var requested: Data?

    static func target(_ session: TerminalSession, tool: ToolPane, in layout: PaneLayout) -> Target {
        guard let pane = tool.source(in: layout) else { return .independent }
        let browser = pane.browser
        guard browser.requestID == nil else { return .waiting }
        guard layout.canLink(pane), let location = browser.currentLocation,
              let local = location.fileLocation, local.source == session.directory.source,
              local.source.instanceID.utf8.elementsEqual(session.directory.source.instanceID.utf8),
              browser.localFiles?.context === session.context else { return .unsupported }
        return .linked(pane: pane.id, tab: pane.selectedTab.id, location: location)
    }

    static func update(_ session: TerminalSession, tool: ToolPane, in layout: PaneLayout) -> Update {
        Update(session: session.id, target: target(session, tool: tool, in: layout), prompt: session.prompt)
    }

    func status(_ session: TerminalSession, tool: ToolPane, in layout: PaneLayout) -> String? {
        guard session.state == .running else { return nil }
        switch Self.target(session, tool: tool, in: layout) {
        case .independent, .waiting: return nil
        case .unsupported: return "仅联动本机目录"
        case .linked:
            if session.prompt?.directory.isEmpty == true { return "终端忙，目录联动已暂停" }
            return failure
        }
    }

    func synchronize(_ session: TerminalSession, tool: ToolPane, in layout: PaneLayout) async {
        let event = Self.update(session, tool: tool, in: layout)
        guard event.target != .waiting, !Task.isCancelled, session.state == .running,
              layout.terminals.current(in: tool) === session else { return }
        guard case let .linked(_, _, location) = event.target, let directory = location.fileLocation,
              let browser = tool.source(in: layout)?.browser else {
            last = nil
            requested = nil
            failure = nil
            return
        }
        // Keep only the live browser destination while a program owns the
        // terminal. ZLE rechecks the prompt number.
        guard let prompt = event.prompt, !prompt.directory.isEmpty else { return }
        let previous = shellPath
        let path = prompt.directory
        // A keystroke can submit a command after the app sends an edit
        // but before ZLE consumes it. Retry only against the next live prompt.
        let interrupted = requested != nil && !prompt.fromEdit && previous == path
        if last != event.target || interrupted {
            failure = nil
            requested = nil
            let initial = previous == nil && prompt.prompt == 1 && directory == session.directory
            if !initial, path != directory.address.local.path {
                guard session.edit(.directory(directory)) else { return }
                requested = directory.address.local.path
            }
            last = event.target
            shellPath = path
            return
        }
        if prompt.fromEdit {
            if let requested, requested != path, previous == path { failure = "终端无法进入此目录" }
            requested = nil
            shellPath = path
            return
        }
        guard previous != path, let destination = location.replacingPath(path) else { return }
        func current() -> Bool {
            !Task.isCancelled && layout.terminals.current(in: tool) === session &&
                Self.update(session, tool: tool, in: layout) == event
        }
        do {
            if destination != location {
                try await browser.visitLinkedDirectory(destination, whileCurrent: current)
            }
            // Consume the receiver's new location before SwiftUI observes it.
            last = Self.target(session, tool: tool, in: layout)
            failure = nil
        } catch {
            guard current() else { return }
            failure = "浏览面板无法进入终端目录"
        }
        requested = nil
        shellPath = path
    }
}

extension TerminalSession {
    /// Validate every item, including private Folio identities, before
    /// inserting a single quoted argument list at the original prompt.
    func insert(_ files: TransferSources, at prompt: UInt64) async throws -> Bool {
        guard self.prompt?.prompt == prompt, self.prompt?.directory.isEmpty == false else { return false }
        let localFiles = LocalDirectorySource(context: context)
        let batch = try await files.resolve(in: directory.source, page: localFiles.page)
        guard self.prompt?.prompt == prompt,
              let values = CopyAsSelection(items: batch.items, location: BrowserLocation(directory))?.values(.shell)
        else { return false }
        let text = values.joined(separator: " ")
        return text.utf8.count <= 16384 && edit(.insertion(text))
    }
}
