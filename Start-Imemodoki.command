#!/bin/bash
set -eu
app="$HOME/Library/Input Methods/Imemodoki.app"
if ! pgrep -fx "$app/Contents/MacOS/Imemodoki" >/dev/null; then
    open -gn "$app"
fi
