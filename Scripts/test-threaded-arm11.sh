#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT

# Compile Cytrus itself. Only host services and serialization/logging headers
# are substituted. Both dispatch paths use the production decoder and ticks.
arm=ThirdParty/Cytrus/core/arm
"${CXX:-c++}" -std=gnu++23 -O3 -Wall -Wextra -Werror -Wno-unused-parameter \
    -DFASTINTERP_DIFFERENTIAL_TEST -ITests/ARM11Host -IThirdParty/Cytrus/include \
    Tests/threaded_arm11_tests.cpp "$arm/fastinterp/fastinterp.cpp" \
    "$arm/fastinterp/fastinterp_decode.cpp" "$arm/dynarmic/arm_tick_counts.cpp" \
    -o "$build_dir/threaded-arm11"
"$build_dir/threaded-arm11"
