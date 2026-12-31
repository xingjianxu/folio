#!/bin/bash
# Install the host's daily-use build. Never silently fall back to ad hoc signing.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

fail() { echo "Folio: $*" >&2; exit 1; }
[[ -d .git && $(git branch --show-current) == master ]] ||
    fail "请从主仓库 master 安装。"

app="$HOME/Applications/Folio.app"
app_id=cn.bixlab.Folio.Local
default_id=cn.bixlab.Folio
derived="$PWD/DerivedData/NativeRelease"
products="$derived/Build/Products/Release"
mkdir -p "$HOME/Applications" "$PWD/DerivedData"
exec 9>"$PWD/DerivedData/install-local.lock"
lockf -t 0 9 || fail "已有安装任务正在运行。"
[[ ! -L "$app" ]] || fail "拒绝覆盖符号链接 ${app}。"

identities=$(security find-identity -v -p codesigning |
    awk '/"Apple Development: / {print $2}')
if [[ -n ${FOLIO_SIGN_IDENTITY:-} ]]; then
    identity=$(echo "$identities" | grep -Fix -- "$FOLIO_SIGN_IDENTITY") ||
        fail "FOLIO_SIGN_IDENTITY 必须是有效的 Apple Development 证书 SHA-1。"
else
    [[ -n "$identities" ]] || fail "找不到有效的 Apple Development 身份，请检查证书、私钥及 WWDR 中间证书。"
    [[ "$identities" != *$'\n'* ]] || fail "存在多个开发证书，请设置 FOLIO_SIGN_IDENTITY 指定 SHA-1。"
    identity=$identities
fi

stage=$(mktemp -d "$HOME/Applications/.folio.XXXXXXXX")
candidate="$stage/Folio.app"
trap 'rm -rf "$stage"' EXIT
echo "正在构建本机 Release…"
log="$PWD/DerivedData/install-local.log"
if ! xcodebuild -project Folio.xcodeproj -scheme Folio \
    -configuration Release -destination 'platform=macOS' -derivedDataPath "$derived" \
    FOLIO_BUNDLE_IDENTIFIER="$app_id" CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
    ONLY_ACTIVE_ARCH=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" build >"$log" 2>&1; then
    tail -30 "$log" >&2
    fail "构建失败，完整日志见 ${log}。"
fi
mv "$products/Folio.app" "$candidate"

verify_component() {
    codesign --verify --strict -R "=anchor apple generic and identifier \"$2\" and certificate leaf = H\"$identity\"" "$1"
}

verify_layout() (
    shopt -s dotglob
    local contents="$1/Contents"
    local entries=("$contents"/MacOS/*)
    [[ ${#entries[@]} == 1 && -f "$contents/MacOS/Folio" && -x "$contents/MacOS/Folio" &&
       ! -e "$contents/Helpers" && ! -e "$contents/Library/LaunchAgents" ]] ||
        fail "应用包结构不符合要求，已停止安装：$1"
)

verify_layout "$candidate"
[[ -f "$candidate/Contents/Resources/folio.sh" ]] || fail "应用包缺少 folio 命令。"
codesign --verify --deep --strict "$candidate"
verify_component "$candidate" "$app_id"

# Do not replace an unrelated app or silently change the installed signing identity.
installed_id=$app_id
if [[ -e "$app" ]]; then
    verify_layout "$app"
    codesign --verify --deep --strict "$app"
    installed_id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
    case "$installed_id" in
        "$default_id") verify_component "$app" "$default_id" ;;
        "$app_id")
            requirement=$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')
            [[ -n "$requirement" ]] && codesign --verify -R "=$requirement" "$candidate" ||
                fail "应用签名身份与现有安装不匹配，已保留 ${app}。" ;;
        *) fail "拒绝覆盖其他应用 ${app}。" ;;
    esac
fi

jobs="$HOME/Library/Application Support/FolioNative/operations.sqlite3"
if [[ -f "$jobs" ]]; then
    active=$(sqlite3 -readonly "$jobs" "SELECT EXISTS(SELECT 1 FROM jobs WHERE active = 1);") ||
        fail "无法安全核对文件任务，保留现有安装。"
    [[ "$active" == 0 ]] || fail "仍有未结束的文件任务，请处理后重新安装。"
fi

# After a failed swap, never delete a previous installation left in staging.
original=$(stat -f %i "$candidate")
trap 'if [[ ! -e "$candidate" || $(stat -f %i "$candidate") == "$original" ]]; then rm -rf "$stage"; fi' EXIT
xcrun swift scripts/install-local.swift "$candidate" "$app" "$installed_id" "$app_id"
codesign --verify --strict --deep "$app"
/bin/bash scripts/install-cli.sh "$candidate"
trap - EXIT
rm -rf "$stage"
echo "已安装并启动 $app"
