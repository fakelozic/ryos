#!/bin/sh
# Screenshot of the nested session (scripts/nested.sh): the whole screen, or one of the shell's
# layers by namespace with some margin around it.
#   scripts/nested-shot.sh out.png              whole screen
#   scripts/nested-shot.sh out.png ryos-tip 40  the tooltip, 40 px around it
set -eu
out=$1
ns=${2:-}
pad=${3:-24}
RT="$HOME/.cache/rn"
sig=$(ls "$RT/hypr" | head -1)
export XDG_RUNTIME_DIR="$RT" WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE="$sig"
if [ -z "$ns" ]; then
  exec timeout 5 grim "$out"
fi
geo=$("$HOME/.local/opt/ryos-hypr/bin/hyprctl" -j layers | NS="$ns" PAD="$pad" /usr/bin/python3 -I -c '
import json, os, sys
ns, pad = os.environ["NS"], int(os.environ["PAD"])
for mon in json.load(sys.stdin).values():
    for level in mon["levels"].values():
        for l in level:
            if l["namespace"] == ns:
                x, y = max(l["x"] - pad, 0), max(l["y"] - pad, 0)
                w, h = l["w"] + 2 * pad, l["h"] + 2 * pad
                print(f"{x},{y} {w}x{h}")
                sys.exit(0)
sys.exit(1)
') || { echo "no layer $ns" >&2; exit 1; }
exec timeout 5 grim -g "$geo" "$out"
