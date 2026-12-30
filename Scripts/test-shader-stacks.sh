#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_stack_dir="$(mktemp -d)"
trap 'rm -rf "$task_stack_dir"' EXIT
"${CXX:-c++}" -std=c++20 -O2 -Wall -Wextra -Werror -IThirdParty/Cytrus/include \
    Tests/shader_stack_tests.cpp -o "$task_stack_dir/tests"
"$task_stack_dir/tests"
