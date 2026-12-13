#!/bin/sh
set -eu

cd "$(dirname "$0")"
app="$PWD/build/Codex Quota Battery.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"

swiftc=$(xcrun --find swiftc)
swift_include=$(cd "$(dirname "$swiftc")/../include/swift" 2>/dev/null && pwd) || swift_include=""
set --
if [ -f "$swift_include/module.modulemap" ] && [ -f "$swift_include/bridging.modulemap" ]; then
    # Some Command Line Tools upgrades leave both definitions of SwiftBridging.
    empty_map="$PWD/build/empty.modulemap"
    overlay="$PWD/build/swift-overlay.yaml"
    : > "$empty_map"
    printf '{"version":0,"case-sensitive":false,"roots":[{"type":"file","name":"%s","external-contents":"%s"}]}\n' \
        "$swift_include/module.modulemap" "$empty_map" > "$overlay"
    set -- -Xcc -ivfsoverlay -Xcc "$overlay"
fi
sdk=$(xcrun --sdk macosx --show-sdk-path)
"$swiftc" "$@" -sdk "$sdk" -target "$(uname -m)-apple-macosx14.0" \
    -O BrandIcons.swift CodexQuota.swift AntigravityQuota.swift QuotaHistory.swift QuotaDetailsController.swift main.swift -o "$app/Contents/MacOS/CodexQuotaBattery"
codesign --force --sign - "$app"
printf '%s\n' "$app"
