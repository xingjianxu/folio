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

xmllint --nonet --noout "$source_svg"
master="$icons/icon_512x512@2x.png"
sips -s format png "$source_svg" --out "$master" >/dev/null

# An empty SVG can produce a valid, fully transparent PNG and ICNS.
xcrun swift - "$master" <<'SWIFT'
import AppKit

let file = URL(fileURLWithPath: CommandLine.arguments[1])
let corners = [(0, 0), (0, 1023), (1023, 0), (1023, 1023)]
guard let data = try? Data(contentsOf: file), let icon = NSBitmapImageRep(data: data),
      icon.pixelsWide == 1024, icon.pixelsHigh == 1024,
      icon.colorAt(x: 512, y: 512)?.alphaComponent == 1,
      corners.allSatisfy({ icon.colorAt(x: $0.0, y: $0.1)?.alphaComponent == 0 }) else {
    FileHandle.standardError.write(Data("请检查 SVG 渲染结果，应为 1024 × 1024，中心不透明且角部透明。\n".utf8))
    exit(1)
}
SWIFT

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
