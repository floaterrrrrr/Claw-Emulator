#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_fan_dir="$(mktemp -d)"
trap 'rm -rf "$task_fan_dir"' EXIT
python3 Tests/check_triangle_fans.py
"${CXX:-c++}" -std=c++20 -O2 -Wall -Wextra -Werror -IThirdParty/Cytrus/include \
    Tests/triangle_fan_tests.cpp -o "$task_fan_dir/tests"
"$task_fan_dir/tests"
