import Darwin
import Foundation
import SwiftTerm

/// SwiftTerm runs the shell in a local pseudoterminal. Two private FIFOs let
/// ZLE consume navigation and drop edits only while the prompt is active.
@MainActor
final class TerminalProcess: @preconcurrency LocalProcessDelegate {
    private weak var session: TerminalSession?
    private lazy var shell = LocalProcess(delegate: self)
    private let folder = URL.temporaryDirectory.appending(path: "FolioShell-\(UUID())")
    private var reader: DispatchSourceRead?
    private var commands: FileHandle?
    private var pending = Data()

    init(session: TerminalSession) { self.session = session }

    func start(at directory: URL) throws {
        guard try LocalFiles.metadata(directory).st_mode & S_IFMT == S_IFDIR else { throw DirectoryFailure(.stale) }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let input = folder.appending(path: "commands").path
            let output = folder.appending(path: "prompt").path
            guard mkfifo(input, 0o600) == 0, mkfifo(output, 0o600) == 0 else { throw LocalFiles.error() }
            let writeFD = open(input, O_RDWR | O_NONBLOCK | O_CLOEXEC)
            guard writeFD >= 0 else { throw LocalFiles.error() }
            commands = FileHandle(fileDescriptor: writeFD, closeOnDealloc: true)
            let readFD = open(output, O_RDWR | O_NONBLOCK | O_CLOEXEC)
            guard readFD >= 0 else { throw LocalFiles.error() }
            let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: .main)
            source.setEventHandler { [weak self] in self?.readPrompt(readFD) }
            source.setCancelHandler { Darwin.close(readFD) }
            reader = source
            source.resume()
            try Self.setup.write(to: folder.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
            var env = ProcessInfo.processInfo.environment
            env["ZDOTDIR"] = folder.path
            env["TERM"] = "xterm-256color"
            env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
            env["PWD"] = directory.path
            shell.startProcess(executable: "/bin/zsh", args: ["-d", "-i"],
                               environment: env.map { "\($0.key)=\($0.value)" }, currentDirectory: directory.path)
            guard shell.running else { throw DirectoryFailure(.io) }
        } catch {
            cleanup()
            throw error
        }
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
            let path = kind == 66 ? Data() : Data(message[(colon + 2)...])
            session?.receive(.init(prompt: number, directory: path, fromEdit: kind == 69))
        }
        if pending.count > 65_536 { pending.removeAll() }
    }

    func send(_ bytes: Data) { shell.send(data: Array(bytes)[...]) }
    func edit(_ bytes: Data) -> Bool {
        guard let commands, bytes.count <= 16_420 else { return false }
        do { try commands.write(contentsOf: bytes); return true }
        catch { return false }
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

    private static let setup = #"""
    PS1='$ '
    unsetopt prompt_sp beep
    typeset -gi _folio_generation=0
    zmodload zsh/system || exit 1
    sysopen -o cloexec -u _folio_input -rw "$ZDOTDIR/commands" || exit 1
    sysopen -o cloexec -u _folio_output -rw "$ZDOTDIR/prompt" || exit 1
    unset ZDOTDIR
    _folio_prompt() {
      (( ++_folio_generation ))
      builtin printf '%d:%s%s\0' $_folio_generation "${1:-P}" "${PWD:A}" >&$_folio_output
    }
    zle-line-init() {
      [[ $CONTEXT == start ]] && _folio_prompt
    }
    zle-line-finish() {
      builtin printf '%d:B\0' $_folio_generation >&$_folio_output
    }
    _folio_edit() {
      local message
      IFS= builtin read -r -d '' -u "$1" message || { zle -F "$1"; return; }
      [[ $CONTEXT == start && ${message%%:*} == $_folio_generation ]] || return
      message=${message#*:}
      case ${message[1]} in
        D) builtin cd -P -- "${message[2,-1]}" 2>/dev/null ;;
        I) LBUFFER+="${message[2,-1]}" ;;
      esac
      _folio_prompt E
      zle -R
    }
    zle -N zle-line-init
    zle -N zle-line-finish
    zle -N _folio_edit
    zle -F -w $_folio_input _folio_edit
    """#
}
