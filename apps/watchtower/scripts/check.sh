#!/bin/sh
# The one command that checks everything and builds the app. Opens no window.
set -eu
cd "$(dirname "$0")/.."
zig fmt --check build.zig build.zig.zon src
# The tests as fast as the app is: in Debug the scenes take five minutes.
zig build -Doptimize=safe
zig build test -Doptimize=safe
zig-out/bin/watchtower --version
