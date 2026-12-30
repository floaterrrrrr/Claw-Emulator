#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_wifi_dir="$(mktemp -d)"
trap 'rm -rf "$task_wifi_dir"' EXIT
swiftc -warnings-as-errors -module-cache-path "$task_wifi_dir/modules" \
    App/GameModel.swift App/ConsoleLibraryModel.swift App/WiFiDropTransfer.swift \
    App/WiFiDropWebUI.swift App/WiFiDropHTTPTransport.swift Tests/wifi_drop_tests.swift \
    -o "$task_wifi_dir/test"
"$task_wifi_dir/test"
