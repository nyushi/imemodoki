#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="$HOME/Library/Input Methods/Imemodoki.app"
config="$HOME/Library/Application Support/Imemodoki"
if [[ -e "$app" ]]; then
    echo "既に $app があります。上書きせず終了します。" >&2
    exit 1
fi
codesign --verify --strict .build/Imemodoki.app
mkdir -p "$config" "$(dirname "$app")"
cp -n settings.json "$config/"
ditto .build/Imemodoki.app "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/Imemodoki" --convert nihongo imemodoki otsu
./Start-Imemodoki.command
