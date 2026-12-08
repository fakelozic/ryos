#!/bin/sh
# Puts a fresh build into the running nested session (scripts/nested.sh) without restarting
# it: copies the Hyprland config (Hyprland reloads it) and ryos' .desktop files, then
# restarts `ryos shell` there.
# Only touches processes whose XDG_RUNTIME_DIR is the nested one.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
T="$HOME/.cache/ryos-nested"
RT="$HOME/.cache/rn"
PREFIX="$HOME/.local/opt/ryos-hypr"

sig=$(ls "$RT/hypr" 2>/dev/null | head -1)
[ -n "$sig" ] || { echo "no nested session running" >&2; exit 1; }

cp "$root/config/hypr/hyprland.lua" "$T/config/hypr/hyprland.lua"
mkdir -p "$T/data/applications"
cp "$root"/data/applications/*.desktop "$T/data/applications/"

# The restart loop first (a shell whose `until` runs ryos), then the shells themselves.
for pid in $(pgrep -f "until ryos shell" || true); do
  if tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | grep -qx "XDG_RUNTIME_DIR=$RT"; then
    kill "$pid"
  fi
done
# Only `ryos shell`: a Settings window stays open, and a `ryos lock` must never be killed.
for pid in $(pgrep -x ryos || true); do
  [ "$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)" = "ryos shell " ] || continue
  if tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | grep -qx "XDG_RUNTIME_DIR=$RT"; then
    kill "$pid"
  fi
done

XDG_RUNTIME_DIR="$RT" HYPRLAND_INSTANCE_SIGNATURE="$sig" "$PREFIX/bin/hyprctl" reload >/dev/null
XDG_RUNTIME_DIR="$RT" HYPRLAND_INSTANCE_SIGNATURE="$sig" "$PREFIX/bin/hyprctl" dispatch \
  'hl.dsp.exec_cmd([==[until ryos shell 2>>"${XDG_STATE_HOME:-$HOME/.local/state}/ryos-shell.log"; do sleep 1; done]==])' >/dev/null
echo "reloaded"
