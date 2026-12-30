#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_review_dir="$(mktemp -d)"
trap 'rm -rf "$task_review_dir"' EXIT
swiftc -warnings-as-errors -module-cache-path "$task_review_dir/modules" \
    App/AppReviewPromptManager.swift Tests/app_review_tests.swift \
    -o "$task_review_dir/test"
"$task_review_dir/test"
