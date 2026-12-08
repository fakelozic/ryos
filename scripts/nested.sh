#!/usr/bin/env bash
# Run a ryos session inside a window on the current desktop: our Hyprland (scripts/hypr/build.sh)
# with config/hypr/hyprland.lua and the freshly built `ryos shell`.
#
#   scripts/nested.sh          start it (stop with: systemctl --user stop ryos-nested.scope)
#
# Isolated from the real session: its own HOME, XDG dirs and runtime dir (on disk under
# ~/.cache/ryos-nested, never /tmp: it is RAM), its own session bus, an empty environment,
# no core dumps, capped memory. Only the parent's Wayland socket is shared: that is the window.
# The real app list (.desktop files) is visible read-only through XDG_DATA_DIRS, so the panel
# shows your apps; anything started inside still gets the throwaway HOME.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
PREFIX=${PREFIX:-$HOME/.local/opt/ryos-hypr}
T=${RYOS_NESTED:-$HOME/.cache/ryos-nested}
# The runtime folder gets its own short path: Hyprland's sockets live at
# <runtime>/hypr/<63-char signature>/.socket2.sock, and a Unix socket path must fit 107 bytes.
RT=${RYOS_NESTED_RUN:-$HOME/.cache/rn}
parent="${XDG_RUNTIME_DIR:?no XDG_RUNTIME_DIR}/${WAYLAND_DISPLAY:?run this from a Wayland desktop}"

[[ -x $PREFIX/bin/Hyprland ]] || { echo "no Hyprland in $PREFIX: run scripts/hypr/build.sh" >&2; exit 1; }
for d in "$T" "$RT"; do
  case "$d" in /tmp/*|/run/*) echo "$d: must be on disk, not RAM" >&2; exit 1 ;; esac
done
(( ${#RT} + 83 <= 107 )) || { echo "RYOS_NESTED_RUN path too long for Hyprland's sockets" >&2; exit 1; }

(cd "$root" && zig build -Doptimize=ReleaseSafe)

# A fresh throwaway world each run. Only this folder is ever cleared.
for d in "$T" "$RT"; do
  if [[ -d $d ]]; then find "$d" -mindepth 1 -delete; fi
done
mkdir -p "$T"/{home,config/hypr,cache,data,state} "$RT"
chmod 700 "$RT"
cp "$root/config/hypr/hyprland.lua" "$T/config/hypr/hyprland.lua"
# ryos' own apps (Settings), where the launcher and panel look for .desktop files.
mkdir -p "$T/data/applications"
cp "$root"/data/applications/*.desktop "$T/data/applications/"

# Wallpaper: RYOS_WALLPAPER (a JPEG or PNG), else the prototype's small one.
mkdir -p "$T/config/ryos"
if [[ -n ${RYOS_WALLPAPER:-} ]]; then
  cp "$RYOS_WALLPAPER" "$T/config/ryos/wallpaper"
elif [[ -f $root/design/wall.b64 ]]; then
  base64 -d "$root/design/wall.b64" > "$T/config/ryos/wallpaper"
fi

exec systemd-run --user --scope --quiet --collect --unit=ryos-nested \
  -p MemoryMax=3G -p MemorySwapMax=512M \
  env -i \
    HOME="$T/home" \
    XDG_CONFIG_HOME="$T/config" \
    XDG_CACHE_HOME="$T/cache" \
    XDG_DATA_HOME="$T/data" \
    XDG_STATE_HOME="$T/state" \
    XDG_RUNTIME_DIR="$RT" \
    WAYLAND_DISPLAY="$parent" \
    PATH="$root/zig-out/bin:$PREFIX/bin:/usr/local/bin:/usr/bin:/bin" \
    XDG_DATA_DIRS="$HOME/.local/share:$HOME/.local/share/flatpak/exports/share:/var/lib/flatpak/exports/share:/usr/local/share:/usr/share" \
    LANG="${LANG:-C.UTF-8}" \
    TZ="${TZ:-:/etc/localtime}" \
    TERM=xterm-256color \
    XCURSOR_SIZE=24 \
  prlimit --core=1:1 \
  dbus-run-session -- "$PREFIX/bin/start-hyprland" --path "$PREFIX/bin/Hyprland"
