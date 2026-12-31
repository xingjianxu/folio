import Foundation
import Observation

/// The session owns both the shell and the display; hiding a panel detaches neither.
@MainActor @Observable
final class TerminalSession: Identifiable {
    enum State: Equatable {
        case starting, running, closing, ended(String)
    }

    enum Edit { case directory(FolioLocation), insertion(String) }

    let id = UUID()
    let number: Int
    var follow = ToolPane.Follow.automatic

    // SwiftTerm's process monitor holds a weak delegate. Keep it alive to reap
    // the child even after its tab or window has gone away.
    private static var processes: [UUID: TerminalSession] = [:]
    static var hasRunningShells: Bool { !processes.isEmpty }
    static func uses(_ volume: VolumeReceipt) -> Bool {
        processes.values.contains { session in
            volume.contains(String(decoding: session.prompt?.directory ?? session.directory.address.local.path, as: UTF8.self))
        }
    }
    static func closeAll() { processes.values.forEach { $0.close() } }

    let directory: FolioLocation
    let context: FolioContext
    let login: TerminalShell
    private(set) var linkUnavailable = false
    let navigation = TerminalNavigation()
    private(set) var prompt: ShellPrompt?
    private(set) var state = State.starting
    @ObservationIgnored private(set) var size = ShellSize(rows: 24, cols: 80)
    @ObservationIgnored lazy var screen = TerminalScreen(session: self)
    @ObservationIgnored private lazy var process = TerminalProcess(session: self)

    init(number: Int, directory: FolioLocation, context: FolioContext, login: TerminalShell = .current) {
        self.login = login
        self.number = number
        self.directory = directory
        self.context = context
    }

    func connect() {
        guard state == .starting else { return }
        do {
            guard directory.source == context.source, directory.address.local.kind == .directory
            else { throw DirectoryFailure(.unsupported) }
            _ = screen
            let linking = try process.start(at: LocalFiles.url(directory.address), using: login)
            state = .running
            linkUnavailable = !linking
            if linking { checkPrompt() }
            Self.processes[id] = self
        } catch {
            state = .ended(error.localizedDescription)
        }
    }

    // The PTY must answer terminal queries and accept input even while a
    // startup file waits for the user. Only edits need a live prompt.
    @ObservationIgnored private var promptTimeout: Task<Void, Never>?

    private func checkPrompt() {
        promptTimeout?.cancel()
        promptTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, state == .running, prompt == nil else { return }
            linkUnavailable = true
        }
    }

    func receive(_ update: ShellPrompt) {
        guard state == .running else { return }
        promptTimeout?.cancel()
        linkUnavailable = false
        prompt = update
    }

    func didExit(_ code: Int32?) {
        promptTimeout?.cancel()
        Self.processes[id] = nil
        prompt = nil
        state = .ended(state == .closing ? "已结束" : code.map { "已退出（\($0)）" } ?? "已结束")
    }

    func resize(cols: Int, rows: Int) {
        guard (1...65535).contains(cols), (1...65535).contains(rows),
              size.cols != cols || size.rows != rows else { return }
        size.cols = UInt32(cols)
        size.rows = UInt32(rows)
        if state == .running { process.resize() }
    }

    @discardableResult
    func input(_ data: Data) -> Bool {
        guard state == .running, !data.isEmpty, data.count <= 4 * 1024 * 1024 else { return false }
        process.send(data)
        return true
    }

    func edit(_ operation: Edit) -> Bool {
        guard state == .running, let current = prompt, !current.directory.isEmpty else { return false }
        var message = Data("\(current.prompt):".utf8)
        switch operation {
        case .directory(let location):
            guard location.source == context.source, location.address.local.kind == .directory else { return false }
            message.append(contentsOf: "D:".utf8)
            message.append(location.address.local.path)
        case .insertion(let text):
            message.append(contentsOf: "I:".utf8)
            message.append(contentsOf: text.utf8)
        }
        guard !message.contains(0), process.edit(message + [0]) else { return false }
        prompt = nil
        checkPrompt()
        return true
    }

    func close() {
        guard state == .running || state == .starting else { return }
        state = .closing
        process.finish()
    }
}
