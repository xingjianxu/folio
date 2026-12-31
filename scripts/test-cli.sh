#!/bin/bash
# Exercise the bundled command without touching the user's home or launching an app.
set -euo pipefail
cd "$(dirname "$0")/.."
export HOME
HOME=$(mktemp -d "${TMPDIR:-/tmp}/folio-cli.XXXXXXXX")
trap 'rm -rf "$HOME"' EXIT
cli="$HOME/folio"
install -m 755 Folio/Resources/folio.sh "$cli"
"$cli" --help | grep -q 'folio \[目录\]'

expect_error() {
    local status=$1 expected=$2
    shift 2
    if "$cli" "$@" >"$HOME/out" 2>"$HOME/err"; then
        echo "命令应失败：folio $*" >&2
        exit 1
    else
        [[ $? == "$status" ]]
    fi
    [[ ! -s "$HOME/out" ]]
    grep -q "$expected" "$HOME/err"
}
expect_error 1 '未找到日常版应用'
expect_error 2 '用法' . ..
expect_error 1 '不是目录' "$HOME/missing"
expect_error 1 '不是目录' "$cli"
echo '命令行检查通过'
