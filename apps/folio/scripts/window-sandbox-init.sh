#!/bin/sh
# Runs inside window-sandbox.sh only: starts the private bus, PipeWire and compositor, then the
# command.
set -eu
grep -q "^Max core file size *1 *1 " /proc/self/limits || { echo "refusing: crash dumps would reach the desktop" >&2; exit 1; }
[ ! -e /dev/snd ] || { echo "refusing: sound devices are visible" >&2; exit 1; }
[ ! -e /dev/dri ] || [ "${FOLIO_GPU:-}" = 1 ] || { echo "refusing: the GPU is visible" >&2; exit 1; }
[ "${XDG_RUNTIME_DIR:-}" = /sandbox/run ] && [ "${HOME:-}" = /sandbox/home ] || { echo "refusing: not in the sandbox" >&2; exit 1; }
[ $# -ge 1 ] || { echo "nothing to run" >&2; exit 2; }
FOLIO_SCREEN=${FOLIO_SCREEN:-1600x1000}
FOLIO_COMPOSITOR=${FOLIO_COMPOSITOR:-mutter}
case $FOLIO_SCREEN in
  [0-9]*x[0-9]*) ;;
  *) echo "FOLIO_SCREEN must be WIDTHxHEIGHT, not $FOLIO_SCREEN" >&2; exit 2 ;;
esac
# No service folders, so this bus can't start portals or anything else.
cat > /tmp/bus.conf <<'CONF'
<busconfig>
  <type>session</type>
  <listen>unix:path=/sandbox/run/bus</listen>
  <policy context="default"><allow send_destination="*"/><allow receive_sender="*"/><allow own="*"/><allow user="*"/></policy>
</busconfig>
CONF
dbus-daemon --config-file=/tmp/bus.conf --fork > /out/dbus.log 2>&1
export DBUS_SESSION_BUS_ADDRESS=unix:path=/sandbox/run/bus
# Mutter's screen cast goes through PipeWire; WirePlumber links its stream to the reader.
pipewire > /out/pipewire.log 2>&1 &
sleep 1
wireplumber > /out/wireplumber.log 2>&1 &
sleep 1
if [ "$FOLIO_COMPOSITOR" = kwin ]; then
  # Its screenshot service answers anyone here, and anyone may be its mouse and keyboard
  # (tests/window/kwin_desk.py): this KWin is nobody's desktop.
  export KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 KWIN_WAYLAND_NO_PERMISSION_CHECKS=1
  kwin_wayland --virtual --socket folio-wayland --width "${FOLIO_SCREEN%x*}" --height "${FOLIO_SCREEN#*x}" --scale "${FOLIO_SCALE:-1}" \
    --no-lockscreen --no-global-shortcuts --no-kactivities > /out/kwin.log 2>&1 &
else
  mutter --headless --wayland --no-x11 --wayland-display folio-wayland --virtual-monitor "$FOLIO_SCREEN" > /out/mutter.log 2>&1 &
fi
tries=0
until [ -S "$XDG_RUNTIME_DIR/folio-wayland" ]; do
  tries=$((tries + 1))
  [ "$tries" -lt 100 ] || { echo "the private compositor did not start" >&2; cat /out/mutter.log /out/kwin.log >&2 2>/dev/null; exit 1; }
  sleep 0.2
done
sleep 1
export WAYLAND_DISPLAY=folio-wayland
exec "$@"
