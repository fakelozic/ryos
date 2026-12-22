#!/bin/sh
# The one command that checks everything and builds the app, side by side. Opens no window.
set -eu
cd "$(dirname "$0")/.."
zig fmt --check build.zig build.zig.zon src
zig build test &
tests=$!
zig build -Doptimize=safe
wait $tests
zig-out/bin/watchtower --version
