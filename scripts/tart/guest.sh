#!/bin/bash
# Runs as the logged-in macOS user, via the Tart guest agent.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LANG=en_US.UTF-8
export DEVELOPER_DIR="$(/usr/bin/xcode-select -p)"
work="$HOME/FolioBuild"
shared="/Volumes/My Shared Files"
# Keep stdout machine-readable for the host. Stream diagnostics to the terminal.
exec 3>&1 1>&2
mkdir -p "$work"
cd "$work"
# Recover leftovers from an interrupted run under the host's VM lock.
for old in "$work"/folio-ui.????????; do
  if [[ -d "$old" && ! -L "$old" && "$old" =~ /folio-ui\.[[:alnum:]]{8}$ ]]; then
    rm -rf -- "$old"
  fi
done
if [[ -d "$work/reports" && ! -L "$work/reports" ]]; then
  for old in "$work"/reports/*.xcresult; do
    if [[ "${old##*/}" =~ ^[0-9]{8}-[0-9]{6}-[a-f0-9]{6}\.xcresult$ ]]; then
      rm -rf -- "$old"
    fi
  done
fi
stage=$(mktemp -d "$work/folio-ui.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
echo "Guest: $(sw_vers -productVersion), user: $(id -un), console: $(stat -f '%Su' /dev/console)"
test "$(id -un)" = "$(stat -f '%Su' /dev/console)"
defaults read -g AppleLanguages
defaults read -g AppleLocale
/usr/bin/osascript -l JavaScript -e 'ObjC.import("Foundation"); $.NSLocale.preferredLanguages.firstObject.js' | grep '^zh-Hans'
/usr/bin/osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSWorkspace.sharedWorkspace.runningApplications.js.filter(a => a.bundleIdentifier.js == "com.apple.finder").map(a => a.localizedName.js).join(",")'
xcodebuild -version
result="$stage/Folio.xcresult"
status=0
if [[ "$2" == host ]]; then
  [[ ! -e "$shared/Folio.xcodeproj" ]] || { echo 'Unexpected source share' >&2; exit 66; }
  cd "$stage"
  /usr/bin/tar -xf "$3/folio-ui.$1.tar"
  action=(test-without-building -testProductsPath "$stage/Folio.xctestproducts")
else
  test -d "$shared/Folio.xcodeproj"
  mkdir -p project
  rsync -ac --delete --exclude=.DS_Store --exclude=xcuserdata "$shared/" project/
  action=(test -project project/Folio.xcodeproj -scheme Folio -configuration Debug -derivedDataPath "$work/DerivedData")
fi
shift 3  # run ID, build mode and product share, followed by the validated -only-testing flags
(( $# > 0 )) || exit 64
xcodebuild "${action[@]}" -destination 'platform=macOS' \
  -parallel-testing-enabled NO -collect-test-diagnostics never -quiet "$@" \
  -resultBundlePath "$result" || status=$?
# Xcode writes a result bundle even without -resultBundlePath. Keep it in the
# disposable stage and send only verification data, never files or attachments.
for section in summary tests; do
  xcrun xcresulttool get test-results "$section" --compact --path "$result" >&3
  echo >&3
done
# Only surface the requested scroll benchmark's numeric activities. Keep stdout
# reserved for the two JSON records and let the existing EXIT trap remove the bundle.
if [[ "$status" == 0 && "$*" == *FolioUITests/ScrollFrameUITests* ]]; then
  for method in testRoundTrips testMixedColdAndWarmRoundTrips testExpandedOutlineRoundTrips; do
    if [[ " $* " == *"FolioUITests/ScrollFrameUITests "* || " $* " == *"FolioUITests/ScrollFrameUITests/$method "* ]]; then
      xcrun xcresulttool get test-results activities --path "$result" \
        --test-id "ScrollFrameUITests/$method()" | grep -Eo 'FolioFrames [[:alnum:] .=/]+'
    fi
  done
fi
if [[ "$status" == 0 ]]; then
  for method in WindowTimingUITests/testWindowFirstDrawAndRecentFiles MenuTimingUITests/testFirstAndRepeatedMenuPresentation; do
    if [[ " $* " == *"FolioUITests/$method "* || " $* " == *"FolioUITests/${method%/*} "* || " $* " == *"FolioUITests "* ]]; then
      xcrun xcresulttool get test-results activities --path "$result" \
        --test-id "$method()" | grep -Eo 'Folio(Window|Menu) [[:alnum:] .=/]+'
    fi
  done
fi
exit "$status"
