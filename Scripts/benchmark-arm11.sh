#!/usr/bin/env bash
# Time the real ARM11 interpreter. Extra arguments are git revisions to compare:
#   bash Scripts/benchmark-arm11.sh origin/main merge/v1.3.0
set -euo pipefail
cd "$(dirname "$0")/.."
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT

names=("working tree" "$@")
rounds="${BENCHMARK_ROUNDS:-6}"
arm=ThirdParty/Cytrus/core/arm
pids=()
for i in "${!names[@]}"; do
    root=.
    if ((i > 0)); then
        root="$build_dir/src$i"
        mkdir "$root"
        git archive "${names[$i]}" "$arm" ThirdParty/Cytrus/include/core/arm \
            ThirdParty/Cytrus/include/common | tar -x -C "$root"
    fi
    # Match shipping code: no FASTINTERP_DIFFERENTIAL_TEST counters. Older
    # revisions are not held to today's warning flags.
    "${CXX:-c++}" -std=gnu++23 -O3 -w -ITests/ARM11Host -I"$root/ThirdParty/Cytrus/include" \
        Tests/arm11_interpreter_benchmark.cpp "$root/$arm/fastinterp/fastinterp.cpp" \
        "$root/$arm/fastinterp/fastinterp_decode.cpp" "$root/$arm/dynarmic/arm_tick_counts.cpp" \
        -o "$build_dir/bench$i" &
    pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done

# Interleave the builds so that clock and thermal drift hit each one equally.
for ((round = 0; round < rounds; ++round)); do
    for i in "${!names[@]}"; do
        "$build_dir/bench$i" | tr -d '\r' | sed "s/^/$i|/" >> "$build_dir/results"
    done
done
for i in "${!names[@]}"; do echo "[$i] ${names[$i]}"; done
echo "Fastest ns per loop over $rounds rounds (host only, not iPhone performance)"
awk -F'|' '
    { if (!($2 in seen)) { seen[$2]; order[++n] = $2 }
      if (!(($2, $1) in best) || $3 < best[$2, $1]) best[$2, $1] = $3
      if ($1 > last) last = $1 }
    END {
        printf "%-22s", "loop"; for (i = 0; i <= last; ++i) printf "%10s", "[" i "]"; print ""
        for (k = 1; k <= n; ++k) {
            printf "%-22s", order[k]
            for (i = 0; i <= last; ++i) printf "%10.2f", best[order[k], i]
            print ""
        }
    }' "$build_dir/results"
