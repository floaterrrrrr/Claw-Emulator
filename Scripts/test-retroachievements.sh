#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v swiftc >/dev/null; then
    echo 'SKIP: RetroAchievements Swift tests require Swift (run by macOS CI).'
    exit 0
fi
task_ra_dir="$(mktemp -d)"
trap 'rm -rf "$task_ra_dir"' EXIT
printf '[%s] Compiling RetroAchievements tests...\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
swiftc -module-cache-path "$task_ra_dir/modules" -O -warnings-as-errors \
    App/GameModel.swift \
    App/RetroAchievements/RetroAchievementsTypes.swift \
    Tests/retroachievements_tests.swift \
    -o "$task_ra_dir/ra-tests"
task_ra_timeout=120
printf '[%s] Running RetroAchievements tests (timeout %ss)...\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$task_ra_timeout"
if command -v python3 >/dev/null; then
    python3 -c '
import subprocess, sys
timeout = float(sys.argv[1])
cmd = sys.argv[2:]
try:
    proc = subprocess.run(cmd, timeout=timeout)
    sys.exit(proc.returncode)
except subprocess.TimeoutExpired:
    print(f"error: RetroAchievements tests timed out after {int(timeout)}s", file=sys.stderr, flush=True)
    sys.exit(124)
' "$task_ra_timeout" "$task_ra_dir/ra-tests"
else
    "$task_ra_dir/ra-tests" &
    task_ra_pid=$!
    (
        sleep "$task_ra_timeout" &
        task_sleep_pid=$!
        trap 'kill "$task_sleep_pid" 2>/dev/null || true; exit 0' TERM
        wait "$task_sleep_pid" 2>/dev/null || true
        if kill -0 "$task_ra_pid" 2>/dev/null; then
            printf 'error: RetroAchievements tests timed out after %ss\n' "$task_ra_timeout" >&2
            kill -TERM "$task_ra_pid" 2>/dev/null || true
            sleep 2
            kill -KILL "$task_ra_pid" 2>/dev/null || true
        fi
    ) &
    task_watch_pid=$!
    task_ra_status=0
    wait "$task_ra_pid" || task_ra_status=$?
    kill "$task_watch_pid" 2>/dev/null || true
    wait "$task_watch_pid" 2>/dev/null || true
    exit "$task_ra_status"
fi
