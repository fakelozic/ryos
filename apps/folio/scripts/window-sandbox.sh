#!/usr/bin/env bash
# Runs a command on private, invisible servers for window tests: a session bus, a PipeWire (Mutter's
# screen cast, for pictures) and a headless Mutter (1600x1000, or FOLIO_SCREEN) that really draws.
# From tape's scripts/window-sandbox.sh, without its sound and media.
# Usage: [FOLIO_SCREEN=WxH] [FOLIO_COMPOSITOR=kwin [FOLIO_SCALE=1.5]] scripts/window-sandbox.sh OUT_DIR COMMAND [ARGS...]
# FOLIO_COMPOSITOR=kwin: a headless KWin instead (it draws and sends frame callbacks only with
# FOLIO_GPU=1).
# Inside: no GPU (unless FOLIO_GPU=1), no sound devices, no real runtime folder, no real session
# bus, no network, and a HOME of its own, so the person's files and settings can't be touched.
# Folio's folder is at /folio (read-only), OUT_DIR at /out.
set -euo pipefail
[ $# -ge 2 ] || { echo "usage: $0 OUT_DIR COMMAND [ARGS...]" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
out=$(realpath "$1"); shift
extra=()
# FOLIO_GPU=1: the GPU's devices, for KWin to draw with. Still headless: nothing shows on the
# real screen.
if [ "${FOLIO_GPU:-}" = 1 ]; then
  extra+=(--dev-bind /dev/dri /dev/dri --setenv FOLIO_GPU 1)
  for n in /dev/nvidia*; do
    if [ -e "$n" ]; then extra+=(--dev-bind "$n" "$n"); fi
  done
  if [ -d /sys/dev/char ]; then extra+=(--ro-bind /sys /sys); fi
fi
# A core limit of exactly 1 keeps crashes in here from reaching the desktop's crash reporter, and
# KDE_DEBUG switches KCrash off.
exec prlimit --core=1:1 -- bwrap --die-with-parent --unshare-all --new-session \
  --ro-bind /usr /usr --ro-bind /etc /etc \
  --symlink usr/bin /bin --symlink usr/sbin /sbin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
  --proc /proc --dev /dev --tmpfs /tmp --tmpfs /run --tmpfs /var \
  --dir /sandbox --perms 0700 --dir /sandbox/run --dir /sandbox/home \
  --ro-bind "$root" /folio --bind "$out" /out \
  --clearenv --setenv KDE_DEBUG 1 --setenv PATH /usr/bin --setenv LANG C.UTF-8 --setenv HOME /sandbox/home \
  --setenv FOLIO_SCREEN "${FOLIO_SCREEN:-1600x1000}" --setenv FOLIO_COMPOSITOR "${FOLIO_COMPOSITOR:-mutter}" --setenv FOLIO_SCALE "${FOLIO_SCALE:-1}" \
  --setenv XDG_RUNTIME_DIR /sandbox/run --chdir /sandbox "${extra[@]}" \
  /bin/sh /folio/scripts/window-sandbox-init.sh "$@"
