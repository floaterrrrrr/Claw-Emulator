#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_achievement_dir="$(mktemp -d)"
trap 'rm -rf "$task_achievement_dir"' EXIT
# CI has the real rcheevos headers, which also proves the stub matches them.
task_achievement_headers=Tests/stubs/rcheevos
if [[ -f .build-headers/rcheevos/rc_client.h ]]; then task_achievement_headers=.build-headers/rcheevos; fi
echo "rcheevos headers: $task_achievement_headers"
"${CXX:-c++}" -std=c++20 -O2 -Wall -Wextra -Werror -I"$task_achievement_headers" -INative/RetroAchievements \
    Tests/achievement_list_tests.cpp -o "$task_achievement_dir/list"
"$task_achievement_dir/list"
"${PYTHON:-python3}" Tests/check_achievement_screens.py
