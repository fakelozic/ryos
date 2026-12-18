#!/usr/bin/env bash
# Folio's check: run it before every commit. Each step runs even when an earlier one fails, and
# the script exits non-zero if any failed. After zui's scripts/check.sh.
#
#   format    zig fmt --check on src and build.zig
#   debug     every test (core, app) and the replays, Debug; the passed count must reach
#             scripts/min-tests, and all 23+ replays must pass
#   safe      the same in ReleaseSafe
#   window    zig build test-window: the app on private, invisible Mutter and KWin
#             (skipped when the sandbox's tools are missing; --no-window skips it)
#
# Not here yet: golden pictures (the view's look is still being matched to design/write.html; the
# shots are compared by eye, `zig build shots -- DIR`), and thread checks (no worker threads yet).
# Measurements are separate: zig build bench -Doptimize=ReleaseSafe.
#
# Usage: scripts/check.sh [--no-window]   (from anywhere inside Folio's folder)
# Build caches stay in .zig-cache and ~/.cache/zig; window pictures go to ~/.cache/folio-tests.
set -u
cd "$(dirname "$0")/.."

window=1
for arg in "$@"; do
    case $arg in
        --no-window) window=0 ;;
        *) echo "usage: $0 [--no-window]" >&2; exit 2 ;;
    esac
done

failed=()
step() {
    local name=$1
    shift
    echo "== $name"
    if "$@"; then
        echo "   ok"
    else
        echo "   FAILED: $name"
        failed+=("$name")
    fi
}

# A fresh id makes every test run again, so the summary has counts instead of "cached".
run_id="$(date +%s%N)"

tests() {
    local mode=$1 log min passed total replays
    log=".zig-cache/check-tests-$mode.log"
    mkdir -p .zig-cache
    zig build test --summary all -Doptimize="$mode" -Dcheck-run="$run_id-$mode" >"$log" 2>&1
    local status=$?
    grep -E 'run test (core|app)|replays passed' "$log" | sed 's/^[|+ -]*/   /'
    if [ $status -ne 0 ]; then
        tail -n 40 "$log" | sed 's/^/   | /'
        return 1
    fi
    read -r passed total < <(sed -n 's/.*; \([0-9]*\)\/\([0-9]*\) tests passed.*/\1 \2/p' "$log" | tail -n 1)
    min=$(grep -v '^#' scripts/min-tests 2>/dev/null | head -n 1 | tr -d '[:space:]')
    # A missing or garbled minimum must fail, not pass by a failed comparison (zui's lesson).
    if ! [[ $min =~ ^[0-9]+$ ]]; then
        echo "   scripts/min-tests has no number in it"
        return 1
    fi
    if [ -z "${passed:-}" ]; then
        echo "   no test count in the summary"
        return 1
    fi
    echo "   $passed/$total tests passed (minimum $min)"
    if [ "$passed" -lt "$min" ]; then
        echo "   fewer tests passed than the recorded minimum: a test file may have been cut off"
        return 1
    fi
    replays=$(sed -n 's/^\([0-9]*\) of \1 replays passed$/\1/p' "$log" | tail -n 1)
    if [ -z "$replays" ]; then
        echo "   the replays didn't all pass, or didn't run"
        return 1
    fi
}

windows() {
    zig build test-window -Doptimize=ReleaseSafe 2>&1 | grep -E '^(PASS|FAIL|SKIP)|pictures and logs' | sed 's/^/   /'
    return "${PIPESTATUS[0]}"
}

step format zig fmt --check src build.zig
step debug tests Debug
step safe tests ReleaseSafe
if [ $window = 1 ]; then
    step window windows
else
    echo "== window"
    echo "   skipped (--no-window)"
fi

if [ ${#failed[@]} -gt 0 ]; then
    echo "FAILED: ${failed[*]}"
    exit 1
fi
echo "all passed"
