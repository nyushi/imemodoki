#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
./build.sh --release
archive=".build/releases/Imemodoki-$version-macOS-arm64.zip"
sha=$(shasum -a 256 "$archive" | cut -d ' ' -f1)
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha/g" scripts/imemodoki.rb.in > .build/releases/imemodoki.rb
echo "Prepared $archive and .build/releases/imemodoki.rb"
