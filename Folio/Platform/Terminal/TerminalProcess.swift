import Darwin
import Foundation
import SwiftTerm

/// Keep directory changes and dropped paths off the terminal input stream.
@MainActor
final class TerminalProcess: @preconcurrency LocalProcessDelegate {
    private weak var session: TerminalSession?
    private lazy var shell = LocalProcess(delegate: self)
    private let folder = URL.temporaryDirectory.appending(path: "FolioShell-\(UUID())")
    private var reader: DispatchSourceRead?
    private var commands: FileHandle?
    private var pending = Data()

    init(session: TerminalSession) { self.session = session }

    func start(at directory: URL, using login: TerminalShell) throws -> Bool {
        guard try LocalFiles.metadata(directory).st_mode & S_IFMT == S_IFDIR else { throw DirectoryFailure(.stale) }
        var env = login.environment
        env["TERM"] = "xterm-256color"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["SHELL"] = login.executable
        env["PWD"] = directory.path
        var arguments = [String]()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            #if DEBUG
            if env["HOME"] == nil && FolioConfiguration.isTesting {
                let home = folder.appending(path: "home")
                try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
                env["HOME"] = home.path
            }
            #endif
            if login.integration != .none {
                try openChannels(for: login.integration)
                arguments = try login.configure(in: folder, environment: &env)
            }
        } catch {
            cleanup()
            #if DEBUG
            if FolioConfiguration.isTesting { throw error }
            #endif
        }
        env["HOME"] = env["HOME"] ?? URL.homeDirectory.path
        // A leading dash in argv[0] selects login mode even for shells without
        // a -l option. The PTY supplies interactive mode.
        let name = URL(filePath: login.executable).lastPathComponent
        shell.startProcess(executable: login.executable, args: arguments,
                           environment: env.map { "\($0.key)=\($0.value)" },
                           execName: "-" + name, currentDirectory: directory.path)
        guard shell.running else { cleanup(); throw DirectoryFailure(.io) }
        return reader != nil
    }

    private func openChannels(for integration: TerminalShell.Integration) throws {
        if integration == .zsh {
            let input = folder.appending(path: "commands").path
            guard mkfifo(input, 0o600) == 0 else { throw LocalFiles.error() }
            let writeFD = open(input, O_RDWR | O_NONBLOCK | O_CLOEXEC)
            guard writeFD >= 0 else { throw LocalFiles.error() }
            commands = FileHandle(fileDescriptor: writeFD, closeOnDealloc: true)
        }
        let output = folder.appending(path: "prompt").path
        guard mkfifo(output, 0o600) == 0 else { throw LocalFiles.error() }
        let readFD = open(output, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard readFD >= 0 else { throw LocalFiles.error() }
        let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: .main)
        source.setEventHandler { [weak self] in self?.readPrompt(readFD) }
        source.setCancelHandler { Darwin.close(readFD) }
        reader = source
        source.resume()
    }

    private func cleanup() {
        reader?.cancel()
        reader = nil
        commands = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func finish() {
        cleanup()
        if shell.running {
            let group = tcgetpgrp(shell.childfd)
            if group > 0 && group != getpgrp() { killpg(group, SIGHUP) }
            shell.terminate()
        }
    }

    private func readPrompt(_ fd: Int32) {
        var bytes = [UInt8](repeating: 0, count: 8192)
        let count = read(fd, &bytes, bytes.count)
        guard count > 0 else { return }
        pending.append(contentsOf: bytes.prefix(count))
        while let end = pending.firstIndex(of: 0) {
            let message = pending[..<end]
            defer { pending.removeSubrange(...end) }
            guard let colon = message.firstIndex(of: 58), colon + 1 < end,
                  let number = UInt64(String(decoding: message[..<colon], as: UTF8.self)) else { continue }
            let kind = message[colon + 1]
            if kind == 69 && commands == nil {
                try? FileManager.default.removeItem(at: folder.appending(path: "commands"))
            }
            let path = kind == 66 ? Data() : Data(message[(colon + 2)...])
            session?.receive(.init(prompt: number, directory: path, fromEdit: kind == 69))
        }
        if pending.count > 65_536 { pending.removeAll() }
    }

    func send(_ bytes: Data) { shell.send(data: Array(bytes)[...]) }
    func edit(_ bytes: Data) -> Bool {
        guard reader != nil, bytes.count <= 16_420 else { return false }
        do {
            if let commands {
                try commands.write(contentsOf: bytes)
                return true
            }
            // fish has no ZLE-style fd watcher. Publish one complete request
            // before waking only the owning shell, never the foreground group.
            guard shell.shellPid > 0, tcgetpgrp(shell.childfd) == shell.shellPid else { return false }
            try bytes.write(to: folder.appending(path: "commands"), options: .atomic)
            return kill(shell.shellPid, SIGWINCH) == 0
        } catch { return false }
    }

    func resize() {
        var size = getWindowSize()
        _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: shell.childfd, windowSize: &size)
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        cleanup()
        session?.didExit(exitCode.map { ($0 >> 8) & 255 })
    }

    func dataReceived(slice: ArraySlice<UInt8>) { session?.screen.feed(byteArray: slice) }

    func getWindowSize() -> winsize {
        winsize(ws_row: UInt16(session?.size.rows ?? 24), ws_col: UInt16(session?.size.cols ?? 80),
                ws_xpixel: 0, ws_ypixel: 0)
    }
}
