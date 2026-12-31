#!/bin/bash
# Exercise the installer without touching the user's home or launching an app.
set -euo pipefail
cd "$(dirname "$0")/.."
export HOME
HOME=$(mktemp -d "${TMPDIR:-/tmp}/folio-cli.XXXXXXXX")
trap 'rm -rf "$HOME"' EXIT
resources=Contents/Resources
app="$HOME/Applications/Folio.app"
old="$HOME/previous.app"
cli="$HOME/.local/bin/folio"
mkdir -p "$app/$resources" "$old/$resources"
cp Folio/Resources/folio.sh "$app/$resources/"

install_command() { /bin/bash scripts/install-cli.sh "$old"; }
install_command
[[ -x "$cli" ]]
install_command
"$cli" --help | grep -q 'folio \[目录\]'

expect_error() {
    local expected=$1
    shift
    if "$cli" "$@" >"$HOME/out" 2>"$HOME/err"; then
        echo "命令应失败：folio $*" >&2
        exit 1
    fi
    [[ ! -s "$HOME/out" ]]
    grep -q "$expected" "$HOME/err"
}
expect_error '未找到日常版应用'
expect_error '用法' . ..
expect_error '不是目录' "$HOME/missing"
expect_error '不是目录' "$app/$resources/folio.sh"

cp "$cli" "$old/$resources/folio.sh"
echo '# next version' >>"$app/$resources/folio.sh"
install_command
cmp "$cli" "$app/$resources/folio.sh"
echo 'other command' >"$cli"
install_command
grep -qx 'other command' "$cli"
mv "$cli" "$HOME/other"
ln -s "$HOME/other" "$cli"
install_command
[[ -L "$cli" ]]
grep -qx 'other command' "$HOME/other"
echo '命令行与安装检查通过'
