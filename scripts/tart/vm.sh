#!/bin/sh
set -eu
umask 077
script_dir=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
unset TART_HOME
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
exec /usr/bin/python3 -B -u "$script_dir/vm.py" "$@"
