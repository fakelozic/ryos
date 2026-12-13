#!/bin/sh
# Runs the tests without crash dumps and with short output.
ulimit -c 0
timeout ${T:-380} zig build test "$@" 2>&1 | grep -v "^failed command\|^    *+-\|^Build Summary\|transitive" | cut -c1-220 | head -${N:-50}
