#!/usr/bin/env bash
# Compile the two actual panels together without starting the window manager.
set -euo pipefail
cd "$(dirname "$0")/../.."
base=c81759e7dd3ed680294c54d0ae5fd7cc0655006d
src=Sources/AppBundle/alpha/FocusBorder
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
    echo 'import AppKit'
    echo 'import SwiftUI'
    echo 'enum Baseline {'
    git show "$base:$src/FocusBorderPlacement.swift" | sed -n '/^struct FocusedWindowBorderStyle/,$p'
    git show "$base:$src/FocusedWindowBorderPanel.swift" | sed '/^import /d; /^extension NSColor/,$d'
    echo '}'
    sed -n '/^struct FocusedWindowBorderStyle/,$p' "$src/FocusBorderPlacement.swift"
    cat "$src/FocusedWindowBorderPanel.swift"
    cat script/benchmarks/BorderBenchmark.swift
} > "$tmp/main.swift"
xcrun swiftc -swift-version 6 -O -target "$(uname -m)-apple-macos13.0" "$tmp/main.swift" -o "$tmp/bench"
"$tmp/bench"
