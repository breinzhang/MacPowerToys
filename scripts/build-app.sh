#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
xcodebuild -project MacPowerToys.xcodeproj -scheme MacPowerToys -configuration Release \
    -sdk "$SDKROOT" -destination 'generic/platform=macOS' -derivedDataPath build \
    ARCHS=arm64 MACOSX_DEPLOYMENT_TARGET=26.0 build

app=build/Build/Products/Release/MacPowerToys.app
find "$app" -type f -print0 | while IFS= read -r -d '' binary; do
    kind=$(file -b "$binary")
    [[ "$kind" == *Mach-O* ]] || continue
    echo "$binary: $kind"
    arch=$(xcrun lipo -archs "$binary")
    echo "$arch"
    [[ "$arch" == arm64 ]]
    xcrun vtool -show-build "$binary" | awk '
        { print }
        $1 == "minos" { valid = ($2 == "26.0") }
        END { exit !valid }'
    xcrun otool -L "$binary" | awk '
        { print }
        NR > 1 && $1 !~ /^\/(System\/Library|usr\/lib)\// { exit 1 }'
    xcrun otool -l "$binary" | awk '/cmd LC_RPATH/ { print; exit 1 }'
done
codesign --verify --deep --strict --verbose=2 "$app"
codesign --display --verbose=4 "$app"
"$app/Contents/MacOS/MacPowerToys" --self-check
