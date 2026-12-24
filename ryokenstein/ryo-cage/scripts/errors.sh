#!/bin/sh
# Builds and shows only the errors.
cd "$(dirname "$0")/.." && zig build "$@" 2>&1 | grep -v "^failed command\|^error: the following" | grep -v "zig-pkg/zui.*-Mroot" | cut -c1-220 | head -80
