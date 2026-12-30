#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
bin=$(swift build -c release --show-bin-path)
stage=$(mktemp -d)
app="$stage/Imemodoki.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp Info.plist "$app/Contents/"
cp "$bin/Imemodoki" "$app/Contents/MacOS/"
xcrun strip -S -x "$app/Contents/MacOS/Imemodoki"
./scripts/notices.sh > "$app/Contents/Resources/ThirdPartyNotices.txt"
for bundle in "$bin"/*.bundle; do
    ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
done
xattr -cr "$app"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/Imemodoki" --convert nihongo imemodoki
if [[ "${1:-}" == --release ]]; then
    version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
    [[ $(uname -m) == arm64 && $(lipo -archs "$app/Contents/MacOS/Imemodoki") == arm64 ]]
    mkdir -p .build/releases
    archive=".build/releases/Imemodoki-$version-macOS-arm64.zip"
    ditto -c -k --keepParent --norsrc --noextattr "$app" "$archive"
    ditto -x -k "$archive" "$stage/check"
    testapp="$stage/check/Imemodoki.app"
    codesign --verify --strict "$testapp"
    "$testapp/Contents/MacOS/Imemodoki" --convert henkan | grep -q '変換'
    python3 scripts/check-archive.py "$archive"
    shasum -a 256 "$archive"
    exit 0
fi
if [[ -d .build/Imemodoki.app ]]; then mv .build/Imemodoki.app "$stage/previous.app"; fi
ditto --noextattr "$app" .build/Imemodoki.app
codesign --verify --strict .build/Imemodoki.app
