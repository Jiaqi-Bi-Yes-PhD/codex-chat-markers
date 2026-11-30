#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="${CODEX_CHAT_MARKERS_BUILD_DIR:-${PROJECT_STARS_BUILD_DIR:-$project_dir/.build}}"
dest="${1:-$build_dir}"
app="$dest/Mark Chats in Codex.app"
mkdir -p "$build_dir/cache" "$app/Contents/MacOS"
swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos13.0" \
    -module-cache-path "$build_dir/cache" "$project_dir"/Sources/*.swift \
    -o "$build_dir/MarkChatsInCodex"
install -m 755 "$build_dir/MarkChatsInCodex" "$app/Contents/MacOS/MarkChatsInCodex"
install -m 644 "$project_dir/Info.plist" "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
