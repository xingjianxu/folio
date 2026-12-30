#!/bin/bash
# Export the editable artwork only when it changes. Xcode uses the checked-in PNGs.
set -euo pipefail
cd "$(dirname "$0")/.."

source_svg=docs/assets/AppIcon.svg
catalog=Folio/Resources/Assets.xcassets/AppIcon.appiconset
work=$(mktemp -d "${TMPDIR:-/tmp}/folio-icon.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
icons="$work/AppIcon.iconset"
mkdir "$icons"

if [[ $(xmllint --nonet --xpath 'boolean(/*[local-name()="svg"]/*)' "$source_svg") != true ]]; then
    echo "无法读取 SVG 图形：$source_svg" >&2
    exit 1
fi
master="$icons/icon_512x512@2x.png"
sips -s format png "$source_svg" --out "$master" >/dev/null
if [[ $(sips -1 -g pixelWidth -g pixelHeight "$master") != *'|pixelWidth: 1024|pixelHeight: 1024|' ]]; then
    echo "请保留 1024 × 1024 的图标画布。" >&2
    exit 1
fi

for points in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ $scale == 2 ]]; then suffix="@2x"; fi
        file="$icons/icon_${points}x${points}$suffix.png"
        [[ $file != "$master" ]] || continue
        pixels=$((points * scale))
        input="$master"
        if [[ $pixels == 16 ]]; then
            # Keep a one-pixel inset at 16 px so macOS doesn't add a backing plate.
            input="$work/small.png"
            sips -c 944 944 "$master" --out "$input" >/dev/null
        fi
        sips -z "$pixels" "$pixels" "$input" --out "$file" >/dev/null
    done
done

# Validate the complete Mac icon set before replacing any project resources.
iconutil --convert icns "$icons" --output "$work/AppIcon.icns"
cp "$icons"/*.png "$catalog/"
