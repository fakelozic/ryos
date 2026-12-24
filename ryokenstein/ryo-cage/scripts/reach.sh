#!/bin/sh
# Which requests the random test reaches, and why its apps end. Works on a copy of the sources.
# Usage: [CARD=/dev/dri/renderD128] scripts/reach.sh [ROUNDS]
set -eu
cd "$(dirname "$0")/.."
rm -rf out/reach && mkdir -p out/reach
cp -r src protocols build.zig build.zig.zon out/reach/
ln -s "$PWD/zig-pkg" "$PWD/parts" out/reach/
cd out/reach
sed -i 's|^        inline for (.{$|        std.debug.print("REQ {s}.{s}\\n", .{ r.interface.name, r.info.name });\n&|' src/client.zig
sed -i 's|^    reason_len = reason.len;|    std.debug.print("WHY {s}\\n", .{reason});\n&|' src/tests.zig
zig build test -Dfuzz-rounds="${1:-300}" ${CARD:+-Dcard=$CARD} -Dtest-filter="no message" > log 2>&1 || true
grep -v "REQ\|WHY\|^failed com" log | cut -c1-200 | head -40
sed 's/^ *//' log | grep "^REQ" | sort | uniq -c | sort -rn | awk '{print $1,$3}' | column -c 180
sed 's/^ *//' log | grep "^WHY" | sed 's/[0-9][0-9]*/N/g; s/-N/N/g' | sort | uniq -c | sort -rn | head -30
