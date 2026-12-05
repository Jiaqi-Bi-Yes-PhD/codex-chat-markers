#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="${CODEX_CHAT_MARKERS_BUILD_DIR:-${PROJECT_STARS_BUILD_DIR:-$project_dir/.build}}"
mkdir -p "$build_dir/cache"
swiftc -swift-version 5 -module-cache-path "$build_dir/cache" \
    "$project_dir/Sources/Markers.swift" "$project_dir/Sources/Stars.swift" "$project_dir/Sources/Sidebar.swift" "$project_dir/Sources/Catalog.swift" \
    "$project_dir/Sources/WindowStack.swift" "$project_dir/Sources/Locator.swift" "$project_dir/Sources/RendererAccessibility.swift" \
    "$project_dir/Sources/SidebarCoordinates.swift" \
    "$project_dir/Sources/Preview.swift" "$project_dir/Sources/MarkerSettings.swift" "$project_dir/Tests/main.swift" \
    -o "$build_dir/MarkChatsInCodexTests"
"$build_dir/MarkChatsInCodexTests" "$@"
