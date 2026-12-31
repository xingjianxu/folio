#!/bin/bash
# Installed as ~/.local/bin/folio with the local build.
set -eu

usage() {
    printf '%s\n' '用法：folio [目录]' '      folio --help' \
        '在 Folio 中打开指定目录。省略目录时打开当前目录。'
}

if [[ $# == 1 && ( $1 == --help || $1 == -h ) ]]; then
    usage
    exit 0
fi
if [[ $# -gt 1 ]]; then
    usage >&2
    exit 2
fi

directory=${1-.}
if [[ ! -d "$directory" ]]; then
    printf 'folio: 目录不存在或不是目录：%s\n' "$directory" >&2
    exit 1
fi
app="$HOME/Applications/Folio.app"
if [[ ! -x "$app/Contents/MacOS/Folio" ]]; then
    printf 'folio: 未找到日常版应用：%s\n' "$app" >&2
    exit 1
fi

# Resolve relative paths and symlinks in the caller's working directory.
unset CDPATH
[[ $directory == /* ]] || directory="./$directory"
cd -P -- "$directory"
# On cold launch AppKit would restore an extra window alongside the URL scene.
# Folio restores its own windows and tabs. Running instances ignore --args.
exec /usr/bin/open -a "$app" "$PWD" --args -ApplePersistenceIgnoreState YES
