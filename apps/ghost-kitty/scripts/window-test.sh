#!/bin/sh
# Opens ghost-kitty on a private, invisible desktop (Folio's sandbox), and clicks and types in it: scripts/window-test.sh BINARY
# [OUT_DIR]. Pictures and logs land in OUT_DIR (default ~/.cache/ghost-kitty-tests; never /tmp, which is RAM).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${2:-${XDG_CACHE_HOME:-$HOME/.cache}/ghost-kitty-tests}
mkdir -p "$out"
cp "$1" "$out/ghost-kitty"; cp "$here/window_test.py" "$out/"
FOLIO_SCREEN=1200x760 exec "$here/../../folio/scripts/window-sandbox.sh" "$out" /usr/bin/python3 -I /out/window_test.py
