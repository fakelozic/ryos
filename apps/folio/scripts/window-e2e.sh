#!/bin/sh
# Folio's window checks (tests/window/window_e2e.py) on private, invisible compositors: Mutter,
# then KWin when it and a GPU are there. `zig build test-window` runs this with the binary it
# built; by hand: scripts/window-e2e.sh FOLIO_BINARY [OUT_DIR]
# (pictures and logs land in OUT_DIR, default ~/.cache/folio-tests/window; never /tmp, which is RAM)
set -eu
[ $# -ge 1 ] || { echo "usage: $0 FOLIO_BINARY [OUT_DIR]" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
bin=$1
out=${2:-${XDG_CACHE_HOME:-$HOME/.cache}/folio-tests/window}
for tool in bwrap mutter dbus-daemon pipewire wireplumber gst-launch-1.0; do
  command -v "$tool" > /dev/null || { echo "SKIP  window checks: $tool is not installed"; exit 0; }
done
rm -rf "$out"; mkdir -p "$out/mutter" "$out/kwin"
cp "$bin" "$out/mutter/folio"
# Side by side; each says its lines at the end.
"$root/scripts/window-sandbox.sh" "$out/mutter" /usr/bin/python3 -I /folio/tests/window/window_e2e.py > "$out/mutter/said" 2>&1 &
mutter=$!
kwin=
if command -v kwin_wayland > /dev/null && [ -e /dev/dri ]; then
  cp "$bin" "$out/kwin/folio"
  FOLIO_GPU=1 FOLIO_COMPOSITOR=kwin "$root/scripts/window-sandbox.sh" "$out/kwin" /usr/bin/python3 -I /folio/tests/window/window_e2e.py > "$out/kwin/said" 2>&1 &
  kwin=$!
else
  echo "SKIP  window checks on KWin: no kwin_wayland, or no GPU"
fi
status=0
wait $mutter || status=1
cat "$out/mutter/said"
if [ -n "$kwin" ]; then
  wait "$kwin" || status=1
  cat "$out/kwin/said"
fi
echo "pictures and logs: $out"
exit $status
