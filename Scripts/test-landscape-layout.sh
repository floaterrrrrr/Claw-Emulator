#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v swiftc >/dev/null; then
    echo 'SKIP: Landscape layout Swift tests require Swift (run by macOS CI).'
    exit 0
fi
task_landscape_dir="$(mktemp -d)"
trap 'rm -rf "$task_landscape_dir"' EXIT
swiftc -module-cache-path "$task_landscape_dir/modules" -O -warnings-as-errors \
    App/LandscapeLayout/LandscapeScreenLayout.swift \
    Tests/landscape_layout_tests.swift \
    -o "$task_landscape_dir/landscape-tests"
"$task_landscape_dir/landscape-tests"
