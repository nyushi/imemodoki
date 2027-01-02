#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
identity=-
if [[ "${1:-}" == --release ]]; then
    # Fail before building if the owner's selected certificate cannot be used.
    source scripts/release-signing.sh
    select_release_identity
elif [[ -f .local/signing-identity ]]; then
    identity=$(<.local/signing-identity)
    if [[ ! $identity =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "Invalid local signing certificate fingerprint." >&2
        exit 1
    fi
fi
# SwiftPM can otherwise stamp the deployment target as the linked SDK.
sdk=$(xcrun --sdk macosx --show-sdk-version)
swift build -c release --only-use-versions-from-resolved-file -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$sdk"
bin=$(swift build -c release --only-use-versions-from-resolved-file --show-bin-path)
stage=$(mktemp -d)
app="$stage/Imemodoki.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp Info.plist "$app/Contents/"
cp "$bin/Imemodoki" "$app/Contents/MacOS/"
xcrun strip -S -x "$app/Contents/MacOS/Imemodoki"
cp Resources/VoiceStart.wav Resources/VoiceNoTarget.wav "$app/Contents/Resources/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
./scripts/notices.sh > "$app/Contents/Resources/ThirdPartyNotices.txt"
for bundle in "$bin"/*.bundle; do
    ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
done
xattr -cr "$app"
codesign --force --sign "$identity" "$app"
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
    verify_release_signer "$testapp"
    "$testapp/Contents/MacOS/Imemodoki" --convert henkan | grep -q '変換'
    python3 scripts/check-archive.py "$archive"
    shasum -a 256 "$archive"
    exit 0
fi
if [[ -d .build/Imemodoki.app ]]; then mv .build/Imemodoki.app "$stage/previous.app"; fi
ditto --noextattr "$app" .build/Imemodoki.app
codesign --verify --strict .build/Imemodoki.app
