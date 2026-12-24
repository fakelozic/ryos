#!/bin/bash
# Runs ryo-cage with real apps, away from the desktop: its own runtime folder and HOME, no network,
# no sound, no session bus. CARD=1 lets it use the graphics card, only for drawing.
# NAMES=1 shows it the apps and icons of this account, to look at.
# NET=1 lets it use the network.
# Usage: scripts/sandbox.sh OUT_DIR [ryo-cage options] -- APP...
#   Inside, OUT_DIR is /out, and the installed apps are on the PATH.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
out=$(realpath "$1")
shift
card=()
if [ -n "${CARD:-}" ]; then
  card=(--dev-bind /dev/dri /dev/dri --ro-bind /sys /sys)
  for d in /dev/nvidia*; do [ -e "$d" ] && card+=(--dev-bind "$d" "$d"); done
fi
if [ -n "${NAMES:-}" ]; then
  card+=(--ro-bind "$HOME/.local/share/icons" /sandbox/home/.local/share/icons)
  card+=(--ro-bind "$HOME/.local/share/applications" /sandbox/home/.local/share/applications)
  card+=(--ro-bind-try "$HOME/.local/share/fonts" /sandbox/home/.local/share/fonts)
  # Their files say where the programs are.
  card+=(--ro-bind "$HOME/.local/bin" "$HOME/.local/bin")
fi
[ -n "${NET:-}" ] && card+=(--share-net --ro-bind /sys/class/net /sys/class/net --ro-bind-try /run/systemd/resolve /run/systemd/resolve)
[ -d /opt/helium ] && card+=(--ro-bind /opt/helium /opt/helium)
# A core limit of 1 keeps a crash in here from the desktop's crash reporter.
exec prlimit --core=1:1 -- bwrap --die-with-parent --unshare-all --new-session \
  --ro-bind /usr /usr --ro-bind /etc /etc \
  --symlink usr/bin /bin --symlink usr/sbin /sbin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
  --proc /proc --dev /dev --tmpfs /tmp --tmpfs /run --tmpfs /var "${card[@]}" \
  --dir /sandbox --perms 0700 --dir /sandbox/run --dir /sandbox/home/Music \
  --ro-bind "$HOME/.local/bin" /apps --ro-bind "${RYO_CAGE:-$root/zig-out/bin/ryo-cage}" /ryo-cage --bind "$out" /out \
  --clearenv --setenv PATH /apps:/usr/bin --setenv LANG C.UTF-8 --setenv HOME /sandbox/home \
  --setenv XDG_DATA_DIRS /out/share:/usr/local/share:/usr/share --setenv XDG_RUNTIME_DIR /sandbox/run --setenv WAYLAND_DEBUG "${WAYLAND_DEBUG:-}" --chdir /sandbox \
  /ryo-cage "$@"
