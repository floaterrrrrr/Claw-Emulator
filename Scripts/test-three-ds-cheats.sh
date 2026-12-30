#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v swiftc >/dev/null; then
    echo 'SKIP: 3DS cheat Swift tests require Swift (run by macOS CI).'
    exit 0
fi
task_cheats_swift_dir="$(mktemp -d)"
trap 'rm -rf "$task_cheats_swift_dir"' EXIT
swiftc -module-cache-path "$task_cheats_swift_dir/modules" -O -warnings-as-errors \
    App/Cheats/CheatStore.swift \
    Tests/three_ds_cheats_tests.swift \
    -o "$task_cheats_swift_dir/cheats-swift-tests"
"$task_cheats_swift_dir/cheats-swift-tests"
