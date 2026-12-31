#!/bin/bash
# The previous signed bundle remains in staging until install-local.sh exits.
set -euo pipefail
source_file="$HOME/Applications/Folio.app/Contents/Resources/folio.sh"
previous="$1/Contents/Resources/folio.sh"
bin="$HOME/.local/bin"
command_path="$bin/folio"

mkdir -p "$bin"
if [[ -L "$command_path" || -e "$command_path" ]]; then
    if [[ -L "$command_path" || ! -f "$command_path" ]] ||
        ! { cmp -s "$command_path" "$source_file" || cmp -s "$command_path" "$previous"; }; then
        echo "已保留已有的 ${command_path}，跳过命令安装。" >&2
        exit 0
    fi
fi

install -m 755 "$source_file" "$command_path"
echo "已安装命令 $command_path"
