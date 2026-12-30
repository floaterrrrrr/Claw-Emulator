#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v swiftc >/dev/null; then echo 'SKIP: external display and controller tests require Swift.'; exit 0; fi
task_console_mode_dir="$(mktemp -d)"
trap 'rm -rf "$task_console_mode_dir"' EXIT
swiftc -warnings-as-errors -module-cache-path "$task_console_mode_dir/modules" \
    App/ExternalDisplaySceneDelegate.swift App/ControllerConsole.swift \
    Tests/console_mode_tests.swift -o "$task_console_mode_dir/test"
"$task_console_mode_dir/test"
