import Darwin
import Foundation

struct TerminalShell {
    enum Integration { case fish, zsh, none }

    let executable: String
    let integration: Integration
    let notice: String?
    let environment: [String: String]

    static var current: Self {
        #if DEBUG
        if FolioConfiguration.isTesting {
            // Tests that exercise the panel should never source the developer's dotfiles.
            return Self(path: "/bin/zsh", environment: [:])
        }
        #endif
        return Self(path: accountPath, environment: ProcessInfo.processInfo.environment)
    }

    nonisolated static var accountPath: String? {
        var record = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var storage = [CChar](repeating: 0, count: max(16_384, sysconf(_SC_GETPW_R_SIZE_MAX)))
        return storage.withUnsafeMutableBufferPointer { buffer in
            guard getpwuid_r(getuid(), &record, buffer.baseAddress, buffer.count, &result) == 0,
                  result != nil, let path = record.pw_shell else { return nil }
            return String(validatingCString: path)
        }
    }

    init(path: String?, environment: [String: String]) {
        self.environment = environment
        guard let path, path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path),
              (try? URL(filePath: path).resolvingSymlinksInPath()
                .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else {
            executable = "/bin/zsh"
            integration = .zsh
            notice = "默认 Shell 不可用，已使用 /bin/zsh"
            return
        }
        executable = path
        switch URL(filePath: path).lastPathComponent {
        case "fish": integration = .fish
        case "zsh": integration = .zsh
        default: integration = .none
        }
        notice = integration == .none ? "此 Shell 不支持目录联动和拖入路径" : nil
    }

    func quote(_ path: String) -> String {
        let escaped = integration == .fish
            ? path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            : path.replacingOccurrences(of: "'", with: "'\\''")
        return "'" + escaped + "'"
    }

    func configure(in folder: URL, environment env: inout [String: String]) throws -> [String] {
        switch integration {
        case .none: return []
        case .fish:
            env["FOLIO_SESSION"] = folder.path
            return ["-C", Self.fish]
        case .zsh:
            try Self.zsh.write(to: folder.appending(path: ".zshenv"), atomically: true, encoding: .utf8)
            env["FOLIO_ZDOTDIR"] = env["ZDOTDIR"]
            env["ZDOTDIR"] = folder.path
            return []
        }
    }

    // A resize and an edit can both wake fish. Only consume the complete request
    // for the current prompt. A repaint never submits the user's command line.
    private static let fish = #"""
    set -g __folio_dir "$FOLIO_SESSION"
    set -e FOLIO_SESSION
    set -g __folio_generation 0
    set -g __folio_idle 0

    function __folio_report
        set -g __folio_generation (builtin math $__folio_generation + 1)
        set -l here (builtin path resolve -Z -- . | builtin string split0)
        or set here "$PWD"
        builtin printf '%d:%s%s\0' $__folio_generation $argv[1] "$here" > "$__folio_dir/prompt"
    end
    function __folio_prompt --on-event fish_prompt --on-event fish_cancel
        set -g __folio_idle 1
        __folio_report P
    end
    function __folio_busy --on-event fish_preexec
        set -g __folio_idle 0
        builtin printf '%d:B\0' $__folio_generation > "$__folio_dir/prompt"
    end
    function __folio_edit --on-signal WINCH
        builtin test "$__folio_idle" = 1; or return
        builtin test -f "$__folio_dir/commands"; or return
        builtin read -l -z -d : generation operation value < "$__folio_dir/commands"; or return
        builtin test "$generation" = "$__folio_generation"; or return
        switch "$operation"
            case D
                builtin cd -- "$value" 2>/dev/null
            case I
                builtin commandline -i -- "$value"
        end
        __folio_report E
        builtin commandline -f repaint
    end
    """#

    // Only intercept .zshenv. Restore the user's lookup path before sourcing it
    // so zsh itself loads the remaining login, interactive and logout files.
    private static let zsh = #"""
    typeset -g _folio_dir="$ZDOTDIR"
    if (( ${+FOLIO_ZDOTDIR} )); then
        export ZDOTDIR="$FOLIO_ZDOTDIR"
        unset FOLIO_ZDOTDIR
    else
        unset ZDOTDIR
    fi
    [[ ! -r ${ZDOTDIR-$HOME}/.zshenv ]] || source "${ZDOTDIR-$HOME}/.zshenv"

    function _folio_setup() {
        emulate -L zsh
        precmd_functions=(${precmd_functions:#_folio_setup})
        typeset -gi _folio_generation=0
        zmodload zsh/system || return
        sysopen -o cloexec -u _folio_input -rw "$_folio_dir/commands" || return
        sysopen -o cloexec -u _folio_output -rw "$_folio_dir/prompt" || return
        autoload -Uz add-zle-hook-widget
        zle -N _folio_edit
        zle -F -w $_folio_input _folio_edit || return
        add-zle-hook-widget line-finish _folio_busy || return
        add-zle-hook-widget line-init _folio_ready
    }
    function _folio_prompt() {
        (( ++_folio_generation ))
        builtin printf '%d:%s%s\0' $_folio_generation "${1:-P}" "${PWD:A}" >&$_folio_output
    }
    function _folio_ready() {
        [[ $CONTEXT == start ]] && _folio_prompt
        return 0
    }
    function _folio_busy() {
        builtin printf '%d:B\0' $_folio_generation >&$_folio_output
    }
    function _folio_edit() {
        emulate -L zsh
        local message
        IFS= builtin read -r -d '' -u "$1" message || { zle -F "$1"; return; }
        [[ $CONTEXT == start && ${message%%:*} == $_folio_generation ]] || return
        message=${message#*:}
        case ${message[1]} in
            D) builtin cd -P -- "${message[3,-1]}" 2>/dev/null; zle reset-prompt ;;
            I) LBUFFER+="${message[3,-1]}" ;;
        esac
        _folio_prompt E
        zle -R
    }
    precmd_functions+=(_folio_setup)
    """#
}
