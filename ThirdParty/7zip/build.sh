#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Build Format7zF as a replaceable, signed, in-process library. No host packages.
set -euo pipefail
here="$SRCROOT/ThirdParty/7zip"
cd "$here"
echo 'a4e374c8f864f51df48c2cfd0e1413ec3b2ea030deae852d6a655402ebb61ac4  7z2606-src.tar.xz' | shasum -a 256 -c -
key=$(shasum -a 256 build.sh ZipPath.inc 7z2606-src.tar.xz | shasum | cut -c1-16)
root="$DERIVED_FILE_DIR/7zip-$key"
mkdir -p "$root"
cd "$root"
if [[ ! -f .ready ]]; then
    tar -xf "$here/7z2606-src.tar.xz"
    handler=CPP/7zip/Archive/Zip/ZipHandler.cpp
    # Insert one private property before kpidPath in GetProperty.
    awk -v patch="$here/ZipPath.inc" '/case kpidPath:/ { while ((getline line < patch)>0) print line; found++ } { print } END { if (found!=1) exit 1 }' "$handler" > handler.tmp
    mv handler.tmp "$handler"
    touch .ready
fi
bundle=CPP/7zip/Bundles/Format7zF
slices=()
for arch in $ARCHS; do
    case "$arch" in arm64) platform=arm64 ;; x86_64) platform=x64 ;; *) exit 1 ;; esac
    make -C "$bundle" -j6 -f "../../cmpl_mac_$platform.mak" >/dev/null
    clang++ -arch "$arch" -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" -std=c++17 -O2 -fPIC \
        -I CPP -I "$here" -DZ7_EXTERNAL_CODECS "$here/Bridge.cpp" "$bundle/b/m_$platform/"*.o \
        -dynamiclib -install_name @rpath/libFolioArchive.dylib -o "$arch.dylib"
    slices+=("$arch.dylib")
done
mkdir -p "$(dirname "$SCRIPT_OUTPUT_FILE_0")"
lipo -create "${slices[@]}" -output "$SCRIPT_OUTPUT_FILE_0"
if [[ "$CODE_SIGNING_ALLOWED" == YES && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$SCRIPT_OUTPUT_FILE_0"
fi
